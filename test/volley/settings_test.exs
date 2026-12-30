defmodule Volley.SettingsTest do
  use Volley.DataCase, async: false
  alias Volley.Settings

  test "defaults are read until something is saved, and unknown keys are ignored" do
    assert Settings.get("default_country") == "US"
    assert Settings.quiet_window() == {540, 1200}
    assert Settings.update(%{"workspace" => " Acme ", "colour" => "red"}) == :ok
    assert Settings.get("workspace") == "Acme"
    refute Map.has_key?(Settings.all(), "colour")
    assert Settings.update(%{"default_timezone" => "Pacific Time"}) == :ok
    assert Settings.get("default_timezone") == "America/Los_Angeles"
  end

  test "each value is checked, and nothing is saved when any of them is wrong" do
    assert {:error, errors} =
             Settings.update(%{"workspace" => " ", "default_country" => "ZZ", "default_timezone" => "Mars/Olympus", "price_micros" => "-1", "quiet_start" => "9am", "stop_reply" => "", "help_reply" => "Text STOP to stop"})

    assert Map.keys(errors) |> Enum.sort() == ~w(default_country default_timezone price_micros quiet_start stop_reply workspace)
    assert Settings.all() == Settings.defaults()
  end

  test "the sending window must open before it closes, whichever end is changed" do
    assert {:error, %{"quiet_end" => "must be later than the start"}} = Settings.update(%{"quiet_start" => "600", "quiet_end" => "600"})
    # 9pm is after the stored 8pm close
    assert {:error, %{"quiet_end" => _}} = Settings.update(%{"quiet_start" => "1260"})
    # 8am is before the stored 9am opening
    assert {:error, %{"quiet_end" => _}} = Settings.update(%{"quiet_end" => "480"})
    assert Settings.quiet_window() == {540, 1200}

    assert Settings.update(%{"quiet_end" => "1320"}) == :ok
    assert Settings.update(%{"quiet_start" => "1260"}) == :ok
    assert Settings.quiet_window() == {1260, 1320}
  end

  test "an automatic reply has a sensible length, since it is paid for each time" do
    assert Settings.update(%{"stop_reply" => String.duplicate("a", 459)}) == :ok
    assert {:error, %{"stop_reply" => "Keep it to 3 parts: this is 4" <> _}} = Settings.update(%{"stop_reply" => String.duplicate("a", 460)})
  end
end
