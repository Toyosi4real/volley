defmodule VolleyWeb.ExportController do
  @moduledoc "CSV downloads. Each account can download only its own."
  use VolleyWeb, :controller
  alias Volley.{Campaigns, Export}

  def contacts(conn, params) do
    list_id = with id when is_binary(id) <- params["list"], {n, ""} <- Integer.parse(id), do: n, else: (_ -> nil)
    q = if is_binary(params["q"]), do: params["q"], else: ""
    send_csv(conn, "contacts", Export.contacts(conn.assigns.current_scope, %{q: q, status: params["status"], list_id: list_id}))
  end

  def campaign(conn, %{"id" => id}) do
    campaign = with {n, ""} <- Integer.parse(id), do: Campaigns.get(conn.assigns.current_scope, n), else: (_ -> nil)

    if campaign do
      send_csv(conn, campaign.name, Export.campaign(campaign))
    else
      conn |> put_flash(:error, "That campaign no longer exists.") |> redirect(to: ~p"/campaigns")
    end
  end

  defp send_csv(conn, name, chunks) do
    slug = name |> String.normalize(:nfd) |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-") |> String.trim("-")
    file = "#{if slug == "", do: "campaign", else: slug}-#{Date.to_iso8601(Date.utc_today())}.csv"

    conn =
      conn
      |> put_resp_content_type("text/csv")
      |> put_resp_header("content-disposition", ~s(attachment; filename="#{file}"))
      |> put_resp_header("cache-control", "no-store")
      |> send_chunked(200)

    Enum.reduce_while(chunks, conn, fn data, conn ->
      case chunk(conn, data) do
        {:ok, conn} -> {:cont, conn}
        {:error, :closed} -> {:halt, conn}
      end
    end)
  end
end
