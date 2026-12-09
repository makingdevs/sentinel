defmodule Sentinel.Analytics.MediaMeterTest do
  use ExUnit.Case, async: true
  alias Sentinel.Analytics.MediaMeter

  def forward(event, measurements, metadata, owner),
    do: send(owner, {:ingress, event, measurements, metadata})

  test "one secondary buffer reports its bytes once on the shared event" do
    id = {__MODULE__, make_ref()}
    event = [:sentinel, :analytics, :ingress]
    :ok = :telemetry.attach(id, event, &__MODULE__.forward/4, self())
    on_exit(fn -> :telemetry.detach(id) end)
    camera = Ecto.UUID.generate()
    {[], state} = MediaMeter.handle_init(%{}, %MediaMeter{camera_id: camera})
    buffer = %Membrane.Buffer{payload: <<1, 2, 3, 4>>}

    assert {[buffer: {:output, ^buffer}], ^state} =
             MediaMeter.handle_buffer(:input, buffer, %{}, state)

    assert_receive {:ingress, ^event, %{bytes: 4}, %{camera_id: ^camera, channel: :secondary}}
    refute_received {:ingress, ^event, _, %{camera_id: ^camera}}
  end
end
