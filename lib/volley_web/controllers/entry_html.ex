defmodule VolleyWeb.EntryHTML do
  @moduledoc "The sign-up and sign-in pages. Plain forms, so they work before the scripts have loaded and password managers know them."
  use VolleyWeb, :html

  def sign_up(assigns) do
    ~H"""
    <Layouts.entry flash={@flash} title="Create your account" lede="For one business: its contacts, campaigns and replies.">
      <p :if={@unclaimed} class="alert note" id="unclaimed"><.icon name="file" /><span>This server already has contacts and campaigns from before it had accounts. The account you create now takes them over.</span></p>
      <p :if={@alert} class="alert" id="form-alert" role="alert"><.icon name="alert" /><span>{@alert}</span></p>
      <.form for={%{}} as={:account} action={~p"/sign-up"} id="sign-up" class="form" novalidate>
        <.account_field id="name" name="account[name]" label="Business name" value={@kept.name} error={@errors[:name]} autocomplete="organization" maxlength="60" required autofocus={@first_bad == :name} />
        <.account_field id="email" name="account[email]" type="email" label="Email" value={@kept.email} error={@errors[:email]} autocomplete="username" maxlength="160" spellcheck="false" autocapitalize="none" required autofocus={@first_bad == :email} />
        <.account_field id="password" name="account[password]" type="password" label="Password" error={@errors[:password]} hint="At least 10 characters. A few words together are easy to remember." autocomplete="new-password" required autofocus={@first_bad == :password} />
        <button type="submit" class="btn primary">Create account</button>
      </.form>
      <:under>
        <p class="entry-alt">Already have an account? <.link href={~p"/sign-in"}>Sign in</.link></p>
        <.demo_entry :if={@demo} />
      </:under>
    </Layouts.entry>
    """
  end

  def sign_in(assigns) do
    ~H"""
    <Layouts.entry flash={@flash} title="Sign in" lede="Welcome back.">
      <p :if={@alert} class="alert" id="form-alert" role="alert"><.icon name="alert" /><span>{@alert}</span></p>
      <.form for={%{}} action={~p"/sign-in"} id="sign-in" class="form" novalidate>
        <.account_field id="email" name="email" type="email" label="Email" value={@email} describedby={@alert && "form-alert"} autocomplete="username" maxlength="160" spellcheck="false" autocapitalize="none" required autofocus={@email in [nil, ""]} />
        <.account_field id="password" name="password" type="password" label="Password" describedby={@alert && "form-alert"} autocomplete="current-password" required autofocus={@email not in [nil, ""]} />
        <button type="submit" class="btn primary">Sign in</button>
      </.form>
      <:under>
        <p class="entry-alt">New here? <.link href={~p"/sign-up"}>Create an account</.link></p>
        <.demo_entry :if={@demo} />
      </:under>
    </Layouts.entry>
    """
  end

  defp demo_entry(assigns) do
    ~H"""
    <.form for={%{}} action={~p"/demo"} id="demo" class="entry-demo">
      <p><strong>Just looking?</strong>A sample shop, shared by everyone who opens it.</p>
      <button type="submit" class="btn">Try the demo</button>
    </.form>
    """
  end
end
