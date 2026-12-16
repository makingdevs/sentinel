defmodule Sentinel.MediaStorage.LocalTest do
  use ExUnit.Case, async: true
  alias Sentinel.MediaStorage

  @moduletag :tmp_dir
  setup %{tmp_dir: directory} do
    roots =
      Map.new(
        [:area_captures, :visitor_snapshots, :hls],
        &{&1, Path.join(directory, to_string(&1))}
      )

    %{options: [backend: :local, roots: roots], roots: roots}
  end

  test "private writes, bounded reads, pagination and idempotent deletion", %{
    options: options,
    roots: roots
  } do
    for namespace <- [:area_captures, :visitor_snapshots] do
      keys = for n <- 1..3, do: String.pad_leading(Integer.to_string(n, 16), 64, "0") <> ".jpg"
      for key <- keys, do: assert(:ok == MediaStorage.write(namespace, key, "jpeg", options))
      [first, second, third] = keys
      assert {:ok, "jpeg"} = MediaStorage.read(namespace, first, options)
      assert {:ok, %{mode: mode}} = File.stat(Path.join(roots[namespace], first))
      assert Bitwise.band(mode, 0o777) == 0o600

      assert {:ok, %{objects: [%{key: ^first}, %{key: ^second}], cursor: ^second}} =
               MediaStorage.list(namespace, Keyword.put(options, :page_size, 2))

      assert {:ok, %{objects: [%{key: ^third}], cursor: nil}} =
               MediaStorage.list(namespace, Keyword.merge(options, page_size: 2, cursor: second))

      assert :ok = MediaStorage.delete(namespace, first, options)
      assert :ok = MediaStorage.delete(namespace, first, options)
      assert {:error, :enoent} = MediaStorage.read(namespace, first, options)
    end
  end

  test "rejects traversal, oversized bodies, symlinks and public roots", %{
    options: options,
    roots: roots,
    tmp_dir: dir
  } do
    key = String.duplicate("a", 64) <> ".jpg"
    assert {:error, _} = MediaStorage.write(:area_captures, "../bad.jpg", "x", options)

    assert {:error, :oversized} =
             MediaStorage.write(:area_captures, key, :binary.copy("x", 8_388_609), options)

    File.mkdir_p!(roots.area_captures)
    File.ln_s!(dir, Path.join(roots.area_captures, key))
    assert {:error, _} = MediaStorage.read(:area_captures, key, options)
    assert {:error, _} = MediaStorage.write(:area_captures, key, "x", options)
    assert {:error, _} = MediaStorage.delete(:area_captures, key, options)
    assert {:error, _} = MediaStorage.write(:hls, "../index.m3u8", "x", options)

    assert {:error, _} =
             MediaStorage.write(:area_captures, key, "x",
               backend: :local,
               roots: %{area_captures: Path.expand("priv/static/media")}
             )
  end

  test "isolates HLS sessions and excludes temporary files", %{options: options, roots: roots} do
    assert :ok = MediaStorage.write(:hls, "session/video_1.m4s", "segment", options)
    assert :ok = MediaStorage.write(:hls, "other/video_1.m4s", "other", options)
    File.write!(Path.join(roots.hls, "session/pending.tmp"), "partial")

    assert {:ok, %{objects: [%{key: "session/video_1.m4s"}], cursor: nil}} =
             MediaStorage.list(:hls, Keyword.put(options, :prefix, "session/"))
  end
end
