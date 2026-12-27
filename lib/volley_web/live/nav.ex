defmodule VolleyWeb.Nav do
  @moduledoc "Keeps the unread count in the side navigation current on every page."
  import Phoenix.Component
  import Phoenix.LiveView

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Volley.PubSub, "nav")
    settings = Volley.Settings.all()

    socket =
      socket
      |> assign(unread: Volley.Messaging.unread_count(), workspace: settings["workspace"], zone: settings["default_timezone"])
      |> attach_hook(:nav, :handle_info, fn
        :unread_changed, socket -> {:halt, assign(socket, unread: Volley.Messaging.unread_count())}
        _other, socket -> {:cont, socket}
      end)

    {:cont, socket}
  end

  @doc "Coalesces a burst of updates into one reload a moment later."
  def soon(socket, after_ms \\ 350) do
    if socket.assigns[:reload_pending] do
      socket
    else
      Process.send_after(self(), :reload, after_ms)
      assign(socket, reload_pending: true)
    end
  end
end
