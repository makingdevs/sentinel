defmodule Sentinel.MediaStorage.PauseTest do
  use ExUnit.Case, async: false
  alias Sentinel.MediaStorage.Pause

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    previous = Application.get_env(:sentinel, :media_pause_root)
    Application.put_env(:sentinel, :media_pause_root, Path.join(dir, "control"))
    on_exit(fn -> Application.put_env(:sentinel, :media_pause_root, previous) end)
    :ok
  end

  test "requires both managers, drained queues and the matching operation token" do
    assert {:ok, nonce} = Pause.request()
    assert {:error, :already_paused} = Pause.request()
    assert Pause.current() == nonce
    refute Pause.status().drained?
    base = %{queued: 1, failures: 0, dropped: 0, discarded: 0}
    Pause.begin(:area_captures, nonce, base)
    Pause.begin(:visitor_snapshots, nonce, base)
    Pause.acknowledge(:area_captures, nonce, %{base | queued: 0})
    refute Pause.status().drained?
    Pause.acknowledge(:visitor_snapshots, nonce, %{base | queued: 0})
    assert Pause.status().drained?
    assert {:error, :pause_token_mismatch} = Pause.release("another")
    assert :ok = Pause.release(nonce)
    assert Pause.current() == nil
    refute Pause.status().drained?
  end

  test "a terminal write failure during drain prevents a clean handshake" do
    {:ok, nonce} = Pause.request()
    Pause.begin(:area_captures, nonce, %{queued: 1, failures: 0})
    Pause.acknowledge(:area_captures, nonce, %{queued: 0, failures: 1})
    Pause.begin(:visitor_snapshots, nonce, %{queued: 0})
    Pause.acknowledge(:visitor_snapshots, nonce, %{queued: 0})
    refute Pause.status().drained?
  end
end
