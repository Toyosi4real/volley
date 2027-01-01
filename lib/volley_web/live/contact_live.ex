defmodule VolleyWeb.ContactLive do
  use VolleyWeb, :live_view
  alias Volley.Audience

  @fields [phone: "Phone number", first_name: "First name", last_name: "Last name", full_name: "Full name, to be split", email: "Email", company: "Company", timezone: "Time zone", tags: "Tags", opt_out: "Opted out"]

  def mount(_params, _session, socket) do
    if connected?(socket), do: Volley.Events.subscribe(socket.assigns.current_scope, "audience")

    {:ok,
     socket
     |> assign(page_title: "Contacts", q: "", status: "all", list_id: nil, limit: 50, modal: nil, selected: nil, form_errors: %{}, form: %{}, form_lists: [], reload_pending: false, ask_list: nil, ask_scheduled: [])
     |> assign(import: nil, fields: @fields)
     |> allow_upload(:csv, accept: ~w(.csv .txt), max_entries: 1, max_file_size: 25_000_000, auto_upload: true)}
  end

  # What is being looked at is in the address, so the back button returns to it and it can be bookmarked.
  def handle_params(params, _uri, socket) do
    q = if is_binary(params["q"]), do: params["q"], else: ""
    status = if params["status"] in ["subscribed", "opted_out"], do: params["status"], else: "all"
    list_id = with id when is_binary(id) <- params["list"], {n, ""} <- Integer.parse(id), do: n, else: (_ -> nil)
    {:noreply, socket |> assign(q: q, status: status, list_id: list_id, limit: 50) |> load()}
  end

  # Typing in the search box replaces the address rather than adding a step back for every pause.
  defp look(socket, changes, opts \\ []) do
    now = Map.merge(Map.take(socket.assigns, [:q, :status, :list_id]), Map.new(changes))
    query = for {key, value} <- [q: now.q, status: now.status, list: now.list_id], value not in ["", "all", nil], do: {key, value}
    push_patch(socket, [to: ~p"/contacts?#{query}"] ++ opts)
  end

  def handle_info(:reload, socket), do: {:noreply, socket |> assign(reload_pending: false) |> load()}
  def handle_info(_, socket), do: {:noreply, VolleyWeb.Nav.soon(socket, 400)}

  # ---- browsing ----

  def handle_event("search", %{"q" => q}, socket), do: {:noreply, look(socket, [q: q], replace: true)}
  def handle_event("status", %{"s" => s}, socket), do: {:noreply, look(socket, status: s)}

  def handle_event("pick-list", %{"id" => id}, socket) do
    list_id = case Integer.parse(id) do {n, ""} -> n; _ -> nil end
    {:noreply, look(socket, list_id: list_id)}
  end

  def handle_event("more", _, socket), do: {:noreply, socket |> assign(limit: socket.assigns.limit + 100) |> load()}
  def handle_event("open", %{"modal" => "import"}, socket), do: {:noreply, assign(socket, modal: "import", import: new_import(socket))}
  def handle_event("open", %{"modal" => m}, socket), do: {:noreply, assign(socket, modal: m, form_errors: %{}, form: %{})}
  def handle_event("close", _, socket), do: {:noreply, assign(socket, modal: nil, selected: nil, ask_list: nil, import: nil)}

  def handle_event("select", %{"id" => id}, socket) do
    case Audience.get_contact(socket.assigns.current_scope, String.to_integer(id)) do
      nil -> {:noreply, load(socket)}
      c -> {:noreply, show(socket, c)}
    end
  end

  def handle_event("add", %{"contact" => params}, socket) do
    list_id = socket.assigns.list_id
    list = list_id && Audience.get_list(socket.assigns.current_scope, list_id)

    if list_id && !list do
      {:noreply, socket |> assign(modal: nil, list_id: nil) |> put_flash(:error, "That list has been deleted, so nobody was added to it.") |> load()}
    else
      case Audience.add_person(socket.assigns.current_scope, with_tags(params), list_id) do
        {:ok, c} -> {:noreply, socket |> assign(modal: nil) |> put_flash(:info, "#{contact_name(c)} added.") |> load()}
        {:already, c} -> {:noreply, socket |> assign(modal: nil) |> put_flash(:info, "#{contact_name(c)} was already a contact with that number, and is on #{list.name} now.") |> load()}
        {:error, cs} -> {:noreply, assign(socket, form_errors: errs(cs), form: params)}
      end
    end
  end

  def handle_event("edit", _, socket) do
    %{contact: c, lists: lists} = socket.assigns.selected
    form = %{"phone" => Volley.Phone.pretty(c.phone), "first_name" => c.first_name, "last_name" => c.last_name, "company" => c.company, "email" => c.email, "timezone" => c.timezone, "tags" => Enum.join(c.tags, ", ")}
    {:noreply, assign(socket, modal: "edit", form: form, form_errors: %{}, form_lists: Enum.map(lists, & &1.id))}
  end

  def handle_event("save-contact", %{"contact" => params} = all, socket) do
    list_ids = for {id, "true"} <- Map.get(all, "lists", %{}), do: String.to_integer(id)

    case Audience.update_contact(socket.assigns.selected.contact, with_tags(params), list_ids) do
      {:ok, c} -> {:noreply, socket |> put_flash(:info, "#{contact_name(c)} saved.") |> show(c) |> load()}
      {:error, cs} -> {:noreply, assign(socket, form_errors: errs(cs), form: params, form_lists: list_ids)}
    end
  end

  def handle_event("new-list", %{"list" => params}, socket) do
    case Audience.create_list(socket.assigns.current_scope, params) do
      {:ok, list} -> {:noreply, socket |> assign(modal: nil) |> put_flash(:info, "List created. Import contacts into it, or add them one by one.") |> look(list_id: list.id)}
      {:error, cs} -> {:noreply, assign(socket, form_errors: errs(cs), form: params)}
    end
  end

  def handle_event("edit-list", _, socket) do
    case Enum.find(socket.assigns.lists, &(&1.id == socket.assigns.list_id)) do
      nil -> {:noreply, load(socket)}
      l -> {:noreply, assign(socket, modal: "edit-list", form_errors: %{}, form: %{"name" => l.name, "description" => l.description})}
    end
  end

  def handle_event("save-list", %{"list" => params}, socket) do
    case Audience.update_list(socket.assigns.current_scope, socket.assigns.list_id, params) do
      {:ok, _} -> {:noreply, socket |> assign(modal: nil) |> put_flash(:info, "List saved.") |> load()}
      {:error, :gone} -> {:noreply, socket |> assign(modal: nil, list_id: nil) |> put_flash(:error, "That list has been deleted.") |> load()}
      {:error, cs} -> {:noreply, assign(socket, form_errors: errs(cs), form: params)}
    end
  end

  def handle_event("ask-delete-list", _, %{assigns: %{list_id: nil}} = socket), do: {:noreply, socket}
  def handle_event("ask-delete-list", _, socket), do: {:noreply, assign(socket, ask_list: socket.assigns.list_id, ask_scheduled: Volley.Campaigns.scheduled_for(socket.assigns.current_scope, socket.assigns.list_id))}

  def handle_event("delete-list", _, socket) do
    Audience.delete_list(socket.assigns.current_scope, socket.assigns.ask_list)
    {:noreply, socket |> assign(ask_list: nil) |> put_flash(:info, "List deleted. Its contacts were kept.") |> look(list_id: nil)}
  end

  def handle_event("opt-out", _, socket) do
    Audience.opt_out(socket.assigns.selected.contact, "manual")
    {:noreply, socket |> assign(modal: nil, selected: nil) |> put_flash(:info, "Marked as opted out. They will not be texted again.") |> load()}
  end

  def handle_event("delete-contact", _, socket) do
    Audience.delete_contact(socket.assigns.current_scope, socket.assigns.selected.contact.id)
    {:noreply, socket |> assign(modal: nil, selected: nil) |> put_flash(:info, "Contact deleted.") |> load()}
  end

  # ---- import ----

  def handle_event("upload-change", params, socket) do
    {:noreply, assign(socket, import: %{socket.assigns.import | pasted: params["pasted"] || "", error: nil})}
  end

  def handle_event("read", params, socket) do
    pasted = String.trim(params["pasted"] || socket.assigns.import.pasted)

    data =
      case uploaded_entries(socket, :csv) do
        {[_ | _], _} -> consume_uploaded_entries(socket, :csv, fn %{path: path}, _ -> {:ok, File.read!(path)} end) |> List.first()
        _ -> if pasted != "", do: pasted
      end

    imp = socket.assigns.import

    case data && Audience.read_csv(socket.assigns.current_scope, data) do
      nil ->
        {:noreply, assign(socket, import: %{imp | error: "Choose a file or paste some rows first."})}

      {:error, why} ->
        {:noreply, assign(socket, import: %{imp | error: "That file could not be read: #{why}."})}

      {:ok, headers, rows} ->
        mapping = Audience.guess_mapping(socket.assigns.current_scope, headers, rows)
        {:noreply, assign(socket, import: %{imp | step: :map, headers: headers, rows: rows, mapping: mapping, error: nil})}
    end
  end

  def handle_event("map", %{"m" => m} = params, socket) do
    imp = socket.assigns.import
    mapping = for {field, idx} <- m, idx != "", into: %{}, do: {String.to_existing_atom(field), String.to_integer(idx)}
    {:noreply, assign(socket, import: %{imp | mapping: mapping, target: params["target"] || imp.target, new_list: params["new_list"] || imp.new_list, all_out: params["all_out"] == "true", error: nil})}
  end

  def handle_event("review", _, socket) do
    imp = socket.assigns.import
    used = Map.values(imp.mapping)

    cond do
      not Map.has_key?(imp.mapping, :phone) -> {:noreply, assign(socket, import: %{imp | error: "Say which column holds the phone number."})}
      length(used) != length(Enum.uniq(used)) -> {:noreply, assign(socket, import: %{imp | error: "The same column is used for two fields."})}
      imp.target == "new" and String.trim(imp.new_list) == "" -> {:noreply, assign(socket, import: %{imp | error: "Give the new list a name."})}
      true -> {:noreply, assign(socket, import: %{imp | step: :review, plan: Audience.plan_import(socket.assigns.current_scope, imp.rows, imp.mapping, all_opted_out: imp.all_out), error: nil})}
    end
  end

  def handle_event("back", _, socket) do
    imp = socket.assigns.import
    {:noreply, assign(socket, import: %{imp | step: if(imp.step == :review, do: :map, else: :upload), error: nil})}
  end

  def handle_event("import", _, socket) do
    imp = socket.assigns.import

    list =
      case imp.target do
        "none" -> {:ok, nil}
        "new" -> with {:ok, l} <- Audience.create_list(socket.assigns.current_scope, %{name: imp.new_list}), do: {:ok, l.id}
        id -> if Audience.get_list(socket.assigns.current_scope, id), do: {:ok, String.to_integer(id)}, else: :gone
      end

    case list do
      {:ok, list_id} ->
        result = Audience.run_import(socket.assigns.current_scope, imp.plan, list_id)
        {:noreply, socket |> assign(import: %{imp | step: :done, result: result}, list_id: list_id || socket.assigns.list_id) |> load()}

      :gone ->
        {:noreply, socket |> assign(list_id: nil, import: %{imp | step: :map, target: "new", error: "That list has been deleted in the meantime. Choose another; nothing was imported yet."}) |> load()}

      {:error, cs} ->
        {:noreply, assign(socket, import: %{imp | step: :map, error: "The list name #{errs(cs)["name"]}."})}
    end
  end

  defp show(socket, c), do: assign(socket, selected: %{contact: c, lists: Audience.contact_lists(socket.assigns.current_scope, c.id)}, modal: "contact")

  defp with_tags(params), do: Map.update(params, "tags", [], fn t -> t |> String.split(",", trim: true) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == "")) |> Enum.uniq() end)

  defp new_import(socket) do
    target = if socket.assigns.list_id, do: to_string(socket.assigns.list_id), else: "new"
    %{step: :upload, headers: [], rows: [], mapping: %{}, plan: nil, all_out: false, target: target, new_list: "", result: nil, error: nil, pasted: ""}
  end

  defp errs(cs), do: Ecto.Changeset.traverse_errors(cs, fn {msg, _} -> msg end) |> Map.new(fn {k, [m | _]} -> {to_string(k), m} end)

  defp load(socket) do
    a = socket.assigns
    opts = %{q: a.q, status: a.status, list_id: a.list_id}
    lists = Audience.lists(a.current_scope)
    list_id = if a.list_id && Enum.any?(lists, &(&1.id == a.list_id)), do: a.list_id
    opts = %{opts | list_id: list_id}

    assign(socket, list_id: list_id, lists: lists, counts: Audience.status_counts(a.current_scope), contacts: Audience.contacts(a.current_scope, Map.put(opts, :limit, a.limit)), total: Audience.count_contacts(a.current_scope, opts))
  end

  defp upload_error(:too_large), do: "That file is larger than 25 MB."
  defp upload_error(:not_accepted), do: "Choose a .csv file."
  defp upload_error(:too_many_files), do: "Choose one file at a time."
  defp upload_error(_), do: "That file could not be uploaded."

  attr :submit, :string, required: true
  attr :form, :map, required: true
  attr :errors, :map, required: true

  defp list_form(assigns) do
    ~H"""
    <form id="list-form" phx-submit={@submit} class="form" autocomplete="off">
      <label class="field"><span>Name</span><input type="text" name="list[name]" value={@form["name"]} maxlength="80" required class={@errors["name"] && "bad"} aria-invalid={@errors["name"] && "true"} phx-mounted={JS.focus()} /><em :if={@errors["name"]}>That name {@errors["name"]}.</em></label>
      <label class="field"><span>Description</span><input type="text" name="list[description]" value={@form["description"]} maxlength="160" placeholder="Where these contacts came from and what they agreed to" /></label>
    </form>
    """
  end

  def render(assigns) do
    assigns = assign(assigns, current: Enum.find(assigns.lists, &(&1.id == assigns.list_id)))

    ~H"""
    <Layouts.app flash={@flash} active={:contacts} unread={@unread} workspace={@workspace} scope={@current_scope}>
      <header class="page-head">
        <div>
          <h1>Contacts</h1>
          <p>{num(@counts.subscribed)} can be texted · {num(@counts.opted_out)} opted out</p>
        </div>
        <div class="actions">
          <button class="btn" phx-click="open" phx-value-modal="add"><.icon name="plus" />Add contact</button>
          <button class="btn primary" phx-click="open" phx-value-modal="import"><.icon name="upload" />Import CSV</button>
        </div>
      </header>

      <div class="split">
        <aside class="lists">
          <h2>Lists</h2>
          <button class={["list-item", @list_id == nil && "on"]} phx-click="pick-list" phx-value-id="" aria-pressed={to_string(@list_id == nil)}>
            <span>All contacts</span><b>{num(@counts.all)}</b>
          </button>
          <button :for={l <- @lists} class={["list-item", @list_id == l.id && "on"]} phx-click="pick-list" phx-value-id={l.id} title={l.description} aria-pressed={to_string(@list_id == l.id)}>
            <span>{l.name}</span><b>{num(l.total)}</b>
          </button>
          <button class="list-new" phx-click="open" phx-value-modal="list"><.icon name="plus" />New list</button>
        </aside>

        <section class="card">
          <p :if={@current && @current.description not in [nil, ""]} class="list-note">{@current.description}</p>
          <div class="toolbar">
            <form id="contact-search" phx-change="search" phx-submit="search" class="search">
              <.icon name="search" />
              <input type="search" name="q" value={@q} placeholder="Search name, company, number or tag" phx-debounce="200" aria-label="Search contacts" />
            </form>
            <div class="seg small" role="group" aria-label="Filter by status">
              <button :for={{k, label} <- [{"all", "All"}, {"subscribed", "Subscribed"}, {"opted_out", "Opted out"}]} type="button" class={@status == k && "on"} phx-click="status" phx-value-s={k} aria-pressed={to_string(@status == k)}>{label}</button>
            </div>
            <div class="toolbar-end" :if={@current}>
              <.link navigate={~p"/campaigns/new?list=#{@current.id}"} class="btn small"><.icon name="campaigns" />Send to this list</.link>
              <button class="icon-btn" phx-click="edit-list" aria-label="Rename or describe this list" title="Rename or describe this list"><.icon name="edit" /></button>
              <button class="icon-btn" phx-click="ask-delete-list" aria-label="Delete this list" title="Delete this list"><.icon name="trash" /></button>
            </div>
          </div>

          <table class="table people" :if={@contacts != []}>
            <thead><tr><th>Name</th><th class="c-phone">Phone</th><th class="c-company">Company</th><th class="c-tags">Tags</th><th>Status</th><th class="c-added">Added</th></tr></thead>
            <tbody>
              <tr :for={c <- @contacts} id={"c-#{c.id}"} class="clickable" phx-click="select" phx-value-id={c.id}>
                <td><span class="who"><span class="avatar">{initials(c)}</span><span><button type="button" class="row-open strong" aria-haspopup="dialog">{Volley.Contact.name(c) || "No name"}</button><small class="mono under">{Volley.Phone.pretty(c.phone)}</small></span></span></td>
                <td class="mono c-phone">{Volley.Phone.pretty(c.phone)}</td>
                <td class="muted c-company"><span title={c.company}>{c.company}</span></td>
                <td class="c-tags"><span :for={t <- Enum.take(c.tags, 2)} class="tag">{t}</span><span :if={length(c.tags) > 2} class="tag" title={c.tags |> Enum.drop(2) |> Enum.join(", ")}>+{length(c.tags) - 2}</span></td>
                <td><.pill status={c.status} /></td>
                <td class="muted nowrap c-added">{ago(c.inserted_at)}</td>
              </tr>
            </tbody>
          </table>
          <div class="more" :if={@contacts != []}>
            <span class="muted">Showing {num(length(@contacts))} of {num(@total)}</span>
            <button :if={length(@contacts) < @total} class="btn" phx-click="more">Show more</button>
            <a href={~p"/export/contacts.csv?#{%{q: @q, status: @status, list: @list_id || ""}}"} class="link" download><.icon name="download" />Download {if @total == @counts.all, do: "all", else: "these"} {num(@total)} as CSV</a>
          </div>
          <.empty :if={@contacts == [] and @counts.all == 0} icon="contacts" title="No contacts yet" body="Import a CSV from your CRM or spreadsheet. Volley checks every number and tells you which it cannot text before anything is saved.">
            <button class="btn primary" phx-click="open" phx-value-modal="import">Import CSV</button>
          </.empty>
          <.empty :if={@contacts == [] and @counts.all > 0} icon="search" title="No contacts match" body={if @q != "", do: "Nothing matches “#{@q}” here.", else: "This view is empty."} />
        </section>
      </div>

      <.modal :if={@modal == "add"} id="add" title="Add a contact" sub={@current && "They will be added to #{@current.name}."} on_close={JS.push("close")}>
        <form id="add-form" phx-submit="add" class="form" autocomplete="off">
          <.contact_fields form={@form} errors={@form_errors} zone={@zone} />
        </form>
        <:footer><button class="btn" phx-click="close">Cancel</button><button class="btn primary" form="add-form" type="submit">Add contact</button></:footer>
      </.modal>

      <.modal :if={@modal == "edit" and @selected} id="edit" title={"Edit #{contact_name(@selected.contact)}"} on_close={JS.push("close")}>
        <form id="edit-form" phx-submit="save-contact" class="form" autocomplete="off">
          <.contact_fields form={@form} errors={@form_errors} zone={@zone} fixed_phone={@selected.contact.status == "opted_out"} />
          <fieldset :if={@lists != []} class="field picks">
            <legend>Lists</legend>
            <label :for={l <- @lists}><input type="checkbox" name={"lists[#{l.id}]"} value="true" checked={l.id in @form_lists} /><span>{l.name}</span></label>
          </fieldset>
        </form>
        <:footer><button class="btn" phx-click="select" phx-value-id={@selected.contact.id}>Cancel</button><button class="btn primary" form="edit-form" type="submit">Save</button></:footer>
      </.modal>

      <.modal :if={@modal == "delete-contact" and @selected} id="ask-delete" title={"Delete #{contact_name(@selected.contact)}?"} on_close={JS.push("close")}>
        <p>Their details, their conversation and their place in past campaign reports are removed for good.{if @selected.contact.status == "opted_out", do: " Their number stays blocked, so importing it again will not make it textable."}</p>
        <p :if={@selected.contact.status == "subscribed"} class="hint">To stop texting them, mark them as opted out instead: a deleted contact can be imported again and texted.</p>
        <:footer><button class="btn" phx-click="select" phx-value-id={@selected.contact.id}>Keep them</button><button class="btn danger solid" phx-click="delete-contact">Delete contact</button></:footer>
      </.modal>

      <.modal :if={@modal == "opt-out" and @selected} id="ask-opt-out" title={"Opt out #{contact_name(@selected.contact)}?"} on_close={JS.push("close")}>
        <p>No campaign will text them again, and nobody can reply to them from the inbox. Only they can undo it, by texting START to your number.</p>
        <:footer><button class="btn" phx-click="select" phx-value-id={@selected.contact.id}>Not now</button><button class="btn danger solid" phx-click="opt-out">Opt them out</button></:footer>
      </.modal>

      <.modal :if={@modal == "list"} id="list" title="New list" sub="A list is the audience of a campaign." on_close={JS.push("close")}>
        <.list_form submit="new-list" form={@form} errors={@form_errors} />
        <:footer><button class="btn" phx-click="close">Cancel</button><button class="btn primary" form="list-form" type="submit">Create list</button></:footer>
      </.modal>

      <.modal :if={@modal == "edit-list" and @current} id="edit-list" title={"Edit “#{@current.name}”"} sub="Campaigns and reports that use it show the new name." on_close={JS.push("close")}>
        <.list_form submit="save-list" form={@form} errors={@form_errors} />
        <:footer><button class="btn" phx-click="close">Cancel</button><button class="btn primary" form="list-form" type="submit">Save</button></:footer>
      </.modal>

      <.modal :if={@ask_list} id="ask-list" title={"Delete “#{@current && @current.name}”?"} on_close={JS.push("close")}>
        <p>The list is removed. {if @current && @current.total == 1, do: "Its one contact stays", else: "Its #{num((@current && @current.total) || 0)} contacts stay"} in All contacts, and past campaign reports are kept.</p>
        <p :if={@ask_scheduled != []} class="hint strong" id="ask-scheduled">{Enum.map_join(@ask_scheduled, ", ", &"“#{&1}”")} {if length(@ask_scheduled) == 1, do: "is scheduled to go to this list and", else: "are scheduled to go to this list and"} will not start without it.</p>
        <:footer><button class="btn" phx-click="close">Keep it</button><button class="btn danger solid" phx-click="delete-list">Delete list</button></:footer>
      </.modal>

      <.modal :if={@modal == "contact" and @selected} id="contact" title={contact_name(@selected.contact)} sub={Volley.Phone.pretty(@selected.contact.phone)} on_close={JS.push("close")}>
        <dl class="facts tall">
          <div><dt>Status</dt><dd><.pill status={@selected.contact.status} /></dd></div>
          <div :if={@selected.contact.status == "opted_out"}><dt>Opted out</dt><dd>{at(@selected.contact.opted_out_at, @zone)} · {case @selected.contact.opt_out_source do
            "campaign:" <> _ -> "replied STOP to a campaign"
            "keyword" -> "texted STOP"
            "import" -> "marked in an imported file"
            "carrier" -> "the carrier says they unsubscribed there"
            _ -> "marked by hand"
          end}</dd></div>
          <div><dt>Company</dt><dd>{@selected.contact.company || "–"}</dd></div>
          <div><dt>Email</dt><dd>{@selected.contact.email || "–"}</dd></div>
          <div><dt>Time zone</dt><dd>{@selected.contact.timezone || "#{@zone} (workspace default)"}</dd></div>
          <div><dt>Lists</dt><dd>{if @selected.lists == [], do: "None", else: Enum.map_join(@selected.lists, ", ", & &1.name)}</dd></div>
          <div><dt>Tags</dt><dd><span :for={t <- @selected.contact.tags} class="tag">{t}</span>{if @selected.contact.tags == [], do: "–"}</dd></div>
        </dl>
        <p :if={@selected.contact.status == "opted_out"} class="hint">Only they can undo this, by texting START to your number. Deleting them does not: the number stays blocked.</p>
        <:footer>
          <button class="btn danger" phx-click="open" phx-value-modal="delete-contact">Delete</button>
          <span class="grow"></span>
          <.link :if={@selected.contact.last_inbound_at} navigate={~p"/inbox/#{@selected.contact.id}"} class="btn">Open conversation</.link>
          <button :if={@selected.contact.status == "subscribed"} class="btn" phx-click="open" phx-value-modal="opt-out"><.icon name="ban" />Mark as opted out</button>
          <button class="btn primary" phx-click="edit">Edit</button>
        </:footer>
      </.modal>

      <.modal :if={@modal == "import" and @import} id="import" wide title="Import contacts" sub={case @import.step do
        :upload -> "Step 1 of 3 · Choose a file"
        :map -> "Step 2 of 3 · Match the columns"
        :review -> "Step 3 of 3 · Check before saving"
        :done -> "Finished"
      end} on_close={JS.push("close")}>
        <form :if={@import.step == :upload} id="import-upload" phx-change="upload-change" phx-submit="read" class="form">
          <label class="drop" phx-drop-target={@uploads.csv.ref}>
            <.live_file_input upload={@uploads.csv} class="sr" />
            <.icon name="file" />
            <strong :if={@uploads.csv.entries == []}>Drop a CSV here, or click to choose</strong>
            <strong :for={e <- @uploads.csv.entries}>{e.client_name} <small>{Float.round(e.client_size / 1024, 1)} KB{if e.progress < 100, do: " · #{e.progress}%"}</small></strong>
            <span>One row per person with a header row. It needs a phone number column; names, company, time zone and tags are optional.</span>
          </label>
          <p :for={err <- Enum.flat_map(@uploads.csv.entries, &upload_errors(@uploads.csv, &1))} class="form-error">{upload_error(err)}</p>
          <p :for={err <- upload_errors(@uploads.csv)} class="form-error">{upload_error(err)}</p>
          <label class="field paste">
            <span>Or paste rows from a spreadsheet, header row first</span>
            <textarea name="pasted" rows="4" phx-debounce="300" placeholder={"first name,last name,phone\nAmara,Okafor,(415) 555-0123"}>{@import.pasted}</textarea>
          </label>
          <p :if={@import.error} class="form-error">{@import.error}</p>
        </form>

        <form :if={@import.step == :map} id="import-map" phx-change="map" phx-submit="review" class="form">
          <p class="hint">{counted(length(@import.rows), "row", "rows")} found. {if Enum.all?(@import.headers, &(&1 == "")), do: "There is no header row, so nobody is left out. Say what each column holds.", else: "Volley guessed the columns from their headers; change any that are wrong."}</p>
          <div class="map-grid">
            <label :for={{field, label} <- @fields} class="field">
              <span>{label}{if field == :phone, do: " (needed)"}</span>
              <select name={"m[#{field}]"}>
                <option value="">{if field == :phone, do: "Choose a column…", else: "Not in this file"}</option>
                <option :for={{h, i} <- Enum.with_index(@import.headers)} value={i} selected={@import.mapping[field] == i}>{if h == "", do: "Column #{i + 1}", else: h}</option>
              </select>
              <small class="sample">{case @import.mapping[field] do
                nil -> " "
                i -> @import.rows |> Enum.take(3) |> Enum.map(fn {_, row} -> Enum.at(row, i) end) |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")
              end}</small>
            </label>
          </div>
          <div class="field-row">
            <label class="field">
              <span>Add them to</span>
              <select name="target">
                <option value="new" selected={@import.target == "new"}>A new list…</option>
                <option :for={l <- @lists} value={l.id} selected={@import.target == to_string(l.id)}>{l.name}</option>
                <option value="none" selected={@import.target == "none"}>No list, just contacts</option>
              </select>
            </label>
            <label class="field" :if={@import.target == "new"}>
              <span>New list name</span>
              <input type="text" name="new_list" value={@import.new_list} maxlength="80" placeholder="March trade show leads" phx-debounce="200" />
            </label>
          </div>
          <label class={["check", @import.all_out && "on"]}>
            <input type="checkbox" name="all_out" value="true" checked={@import.all_out} />
            <span>
              <strong>Everyone in this file has opted out</strong>
              <small>For a do-not-text list from another service. They are saved as opted out, and no campaign will text them.</small>
            </span>
          </label>
          <p :if={@import.error} class="form-error">{@import.error}</p>
        </form>

        <div :if={@import.step == :review} class="review">
          <div class="review-tiles">
            <div class="ok"><strong>{num(@import.plan.new)}</strong><span>{if @import.plan.new == 1, do: "new contact", else: "new contacts"}</span></div>
            <div><strong>{num(@import.plan.existing)}</strong><span>{if @import.plan.existing == 1, do: "already a contact", else: "already contacts"}</span></div>
            <div class={@import.plan.duplicate > 0 && "warn"}><strong>{num(@import.plan.duplicate)}</strong><span>repeated in the file</span></div>
            <div class={@import.plan.invalid > 0 && "bad"}><strong>{num(@import.plan.invalid)}</strong><span>cannot be texted</span></div>
          </div>
          <p class="hint" id="lost-zones" :if={@import.plan.lost_zones != []}>
            <strong>{counted(length(@import.plan.lost_zones), "row has a time zone", "rows have a time zone")} Volley does not know</strong>, such as “{hd(@import.plan.lost_zones)}”.
            Sending hours will use the workspace's, {@zone}, for {if length(@import.plan.lost_zones) == 1, do: "this person", else: "these people"}. To fix that first, write zones like America/Chicago or Pacific in the file.
          </p>
          <p class="hint" id="marked-out" :if={@import.plan.marked_out > 0}><strong>{counted(@import.plan.marked_out, "person is", "people are")} marked as opted out in this file.</strong> They will be opted out here too, whether they are new or already a contact.</p>
          <p class="hint" :if={@import.plan.suppressed > 0}>{counted(@import.plan.suppressed, "new contact", "new contacts")} opted out before being deleted. {if @import.plan.suppressed == 1, do: "They are", else: "They are all"} imported as opted out and will not be texted.</p>
          <p class="hint" :if={@import.plan.existing > 0}>People who are already contacts keep their details; only blanks are filled in, and tags are added to theirs.{if @import.plan.opted_out > 0, do: " #{num(@import.plan.opted_out)} of them opted out and stay opted out."}</p>
          <div :if={@import.plan.invalid + @import.plan.duplicate > 0} class="problem-rows">
            <h3>Rows that will be left out</h3>
            <table class="table tight">
              <thead><tr><th>Row</th><th>Value</th><th>Why</th></tr></thead>
              <tbody>
                <tr :for={e <- @import.plan.entries |> Enum.filter(&(&1.kind in [:invalid, :duplicate])) |> Enum.take(8)}>
                  <td class="num">{e.line}</td><td class="mono">{if e.raw == "", do: "(blank)", else: e.raw}</td><td>{String.capitalize(e.why)}</td>
                </tr>
              </tbody>
            </table>
            <p :if={@import.plan.invalid + @import.plan.duplicate > 8} class="muted">and {num(@import.plan.invalid + @import.plan.duplicate - 8)} more.</p>
          </div>
          <p class="consent"><.icon name="shield" />Only import people who agreed to get texts from you. Texting people without their consent is against the law in most countries.</p>
        </div>

        <div :if={@import.step == :done} class="done">
          <div class="done-icon"><.icon name="check" /></div>
          <h3>{counted(@import.result.added, "contact", "contacts")} added</h3>
          <p>{num(@import.result.updated)} already in your contacts · {counted(@import.result.skipped, "row", "rows")} left out</p>
        </div>

        <:footer>
          <button :if={@import.step in [:map, :review]} class="btn" phx-click="back">Back</button>
          <span class="grow"></span>
          <button :if={@import.step != :done} class="btn" phx-click="close">Cancel</button>
          <button :if={@import.step == :upload} class="btn primary" form="import-upload" type="submit">Continue</button>
          <button :if={@import.step == :map} class="btn primary" form="import-map" type="submit">Check the rows</button>
          <button :if={@import.step == :review} class="btn primary" phx-click="import" disabled={@import.plan.new + @import.plan.existing == 0} phx-disable-with="Importing…">Import {counted(@import.plan.new + @import.plan.existing, "contact", "contacts")}</button>
          <button :if={@import.step == :done} class="btn primary" phx-click="close">Done</button>
        </:footer>
      </.modal>
    </Layouts.app>
    """
  end

  attr :form, :map, required: true
  attr :errors, :map, required: true
  attr :zone, :string, required: true
  attr :fixed_phone, :boolean, default: false

  # A contact's details, for adding one and for correcting one.
  defp contact_fields(assigns) do
    ~H"""
    <label class="field">
      <span>Phone number</span>
      <input type="tel" name="contact[phone]" value={@form["phone"]} placeholder="(415) 555-0123" required readonly={@fixed_phone} class={@errors["phone"] && "bad"} aria-invalid={@errors["phone"] && "true"} phx-mounted={!@fixed_phone && JS.focus()} />
      <em :if={@errors["phone"]}>That {@errors["phone"]}.</em>
      <small :if={@fixed_phone}>They opted out with this number, so it cannot be changed.</small>
    </label>
    <div class="field-row">
      <label class="field"><span>First name</span><input type="text" name="contact[first_name]" value={@form["first_name"]} maxlength="80" /></label>
      <label class="field"><span>Last name</span><input type="text" name="contact[last_name]" value={@form["last_name"]} maxlength="80" /></label>
    </div>
    <div class="field-row">
      <label class="field"><span>Company</span><input type="text" name="contact[company]" value={@form["company"]} maxlength="200" /></label>
      <label class="field"><span>Email</span><input type="text" inputmode="email" name="contact[email]" value={@form["email"]} maxlength="200" /></label>
    </div>
    <div class="field-row">
      <label class="field"><span>Time zone</span><input type="text" name="contact[timezone]" value={@form["timezone"]} list="zones" placeholder={@zone} class={@errors["timezone"] && "bad"} aria-invalid={@errors["timezone"] && "true"} /><em :if={@errors["timezone"]}>That {@errors["timezone"]}, e.g. America/Chicago.</em></label>
      <label class="field"><span>Tags, separated by commas</span><input type="text" name="contact[tags]" value={@form["tags"]} placeholder="vip, in-store" /></label>
    </div>
    <.zone_list />
    """
  end
end
