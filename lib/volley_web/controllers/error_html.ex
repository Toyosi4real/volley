defmodule VolleyWeb.ErrorHTML do
  @moduledoc """
  The pages shown when an address does not exist or something breaks. They
  stand alone: no layout, no live connection and no database, since any of
  those may be what broke.
  """
  use VolleyWeb, :html

  def render("404.html", assigns), do: page(Map.merge(assigns, %{title: "There is nothing at this address", text: "The link may be old, or the page may have been deleted."}))
  def render("500.html", assigns), do: page(Map.merge(assigns, %{title: "Something went wrong", text: "The page could not be shown. Campaigns that are sending carry on by themselves. Try again in a moment."}))

  # Anything else says what it is: "403.html" becomes "Forbidden".
  def render(template, assigns), do: page(Map.merge(assigns, %{title: Phoenix.Controller.status_message_from_template(template), text: "The request could not be completed."}))

  defp page(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{@title} · Volley</title>
        <link rel="icon" type="image/svg+xml" href={~p"/images/mark.svg"} />
        <script>
          (function () {
            var t = localStorage.getItem("volley-theme");
            if (t !== "light" && t !== "dark") t = matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
            document.documentElement.dataset.theme = t;
          })();
        </script>
        <link rel="stylesheet" href={~p"/assets/css/app.css"} />
      </head>
      <body>
        <main class="error-page">
          <img src={~p"/images/mark.svg"} width="44" height="44" alt="" />
          <h1>{@title}</h1>
          <p>{@text}</p>
          <a href={~p"/"} class="btn primary">Go to the overview</a>
        </main>
      </body>
    </html>
    """
  end
end
