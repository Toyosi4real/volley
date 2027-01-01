defmodule VolleyWeb.ErrorHTMLTest do
  use VolleyWeb.ConnCase, async: true
  import Phoenix.Template, only: [render_to_string: 4]

  test "an address that does not exist, and a page that breaks, get a page that says so and leads back" do
    for {template, words} <- [{"404", "There is nothing at this address"}, {"500", "Something went wrong"}, {"403", "Forbidden"}] do
      html = render_to_string(VolleyWeb.ErrorHTML, template, "html", [])
      assert html =~ "<!DOCTYPE html>"
      assert html =~ "<h1>#{words}</h1>" or html =~ ~r{<h1[^>]*>#{words}</h1>}
      assert html =~ ~s(href="/")
    end
  end

  test "the 404 page is what an unknown address really answers with", %{conn: conn} do
    assert conn |> get("/no-such-page") |> html_response(404) =~ "There is nothing at this address"
  end
end
