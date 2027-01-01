defmodule VolleyWeb.Nav do
  @moduledoc "Keeps the unread count and the workspace's name in the side navigation current on every page."
  import Phoenix.Component
  import Phoenix.LiveView

  def on_mount(:default, _params, _session, socket) do
    scope = socket.assigns.current_scope
    if connected?(socket), do: Volley.Events.subscribe(scope, "nav")
    settings = Volley.Settings.all(scope)

    socket =
      socket
      |> assign(unread: Volley.Messaging.unread_count(scope), workspace: settings["workspace"], zone: settings["default_timezone"])
      |> attach_hook(:nav, :handle_info, fn
        :unread_changed, socket -> {:halt, assign(socket, unread: Volley.Messaging.unread_count(scope))}
        :renamed, socket -> {:halt, assign(socket, workspace: Volley.Settings.get(scope, "workspace"))}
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
