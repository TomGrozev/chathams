defmodule Chathams.ClockTest do
  # Not async: the test moves one process-global date.
  use ExUnit.Case, async: false

  alias Chathams.Clock

  setup do
    previous = Application.get_env(:chathams, Clock)

    on_exit(fn ->
      case previous do
        nil -> Application.delete_env(:chathams, Clock)
        value -> Application.put_env(:chathams, Clock, value)
      end
    end)

    :ok
  end

  test "falls back to the system date" do
    Application.delete_env(:chathams, Clock)

    assert Clock.today() == Date.utc_today()
  end

  test "a test can move today" do
    Application.put_env(:chathams, Clock, today: ~D[2030-01-15])

    assert Clock.today() == ~D[2030-01-15]
  end
end
