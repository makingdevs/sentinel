defmodule Mix.Tasks.Media.Storage do
  use Mix.Task
  @shortdoc "Inventory, copy, verify or restore private media without starting capture pipelines"
  @moduledoc """
  Run with AWS credentials exported in the same shell. Local remains the default backend.

      mix media.storage inventory --output tmp/s3-migration/inventory.json
      mix media.storage copy --manifest tmp/s3-migration/copy.jsonl --limit 10
      mix media.storage copy --manifest tmp/s3-migration/copy.jsonl
      mix media.storage verify --manifest tmp/s3-migration/verify.jsonl
      mix media.storage restore --manifest tmp/s3-migration/restore.jsonl
      mix media.storage reconcile --manifest tmp/s3-migration/copy.jsonl
      mix media.storage pause
      mix media.storage pause-status
      mix media.storage resume --nonce TOKEN
      mix media.storage cleanup

  `copy` and `restore` preserve originals. Each journal is bound to its direction,
  destination and local roots. Reuse the same journal to resume, and use a separate
  journal for verification. Verification checks every active reference again.
  Before a final delta, verification or restore, stop/drain writers and retention
  in the running Sentinel instance. HLS is regenerated after a backend switch.
  This task starts only HTTP and database dependencies, never Sentinel's writers.
  """

  @impl true
  def run(args) do
    {options, commands, invalid} =
      OptionParser.parse(args,
        strict: [
          manifest: :string,
          output: :string,
          limit: :integer,
          prefix: :string,
          nonce: :string
        ]
      )

    if invalid != [], do: Mix.raise("Invalid media.storage options")
    if options[:limit] != nil and options[:limit] < 1, do: Mix.raise("--limit must be positive")
    Mix.Task.run("app.config")
    Logger.configure(level: :warning)
    {:ok, _} = Application.ensure_all_started(:req)
    {:ok, _} = Application.ensure_all_started(:ecto_sql)
    {:ok, _} = Application.ensure_all_started(:postgrex)

    # with_repo starts and stops only the repository when necessary.
    case Ecto.Migrator.with_repo(Sentinel.Repo, fn _repo -> execute(commands, options) end,
           pool_size: 8
         ) do
      {:ok, result, _apps} -> result
      {:error, _} -> Mix.raise("Cannot start media storage repository")
    end
  end

  defp execute(["pause"], _options) do
    case Sentinel.MediaStorage.Pause.request() do
      {:ok, nonce} ->
        Mix.shell().info(
          "Pause requested; nonce=#{nonce}. Check pause-status before stopping Sentinel."
        )

      {:error, reason} ->
        Mix.raise("Pause not requested: #{inspect(reason)}")
    end
  end

  defp execute(["pause-status"], _options),
    do: Mix.shell().info(inspect(Sentinel.MediaStorage.Pause.status()))

  defp execute(["resume"], options) do
    case Sentinel.MediaStorage.Pause.release(options[:nonce]) do
      :ok -> Mix.shell().info("Capture pause released; managers resume on their next sync")
      {:error, reason} -> Mix.raise("Pause not released: #{inspect(reason)}")
    end
  end

  defp execute(["cleanup"], _options),
    do: Mix.shell().info(inspect(Sentinel.MediaStorage.Cleanup.drain()))

  defp execute(["inventory"], options) do
    report = Sentinel.MediaStorage.Inventory.scan()
    output = options[:output] || "tmp/s3-migration/inventory.json"
    :ok = File.mkdir_p(Path.dirname(output))
    :ok = File.write(output, Jason.encode!(json_value(report), pretty: true), [:binary, :sync])
    :ok = File.chmod(output, 0o600)

    Mix.shell().info(
      "References=#{report.references} bytes=#{report.bytes} missing=#{length(report.missing)} unsafe=#{length(report.unsafe)} orphans=#{length(report.orphans)}; report=#{output}"
    )

    if report.missing != [] or report.unsafe != [],
      do: Mix.raise("Resolve missing/unsafe references before copying")
  end

  defp execute([command], options) when command in ["copy", "verify", "restore", "reconcile"] do
    manifest = options[:manifest] || Mix.raise("--manifest is required")

    mode =
      case command do
        "copy" -> :copy
        "verify" -> :verify
        "restore" -> :restore
        "reconcile" -> :reconcile
      end

    storage = [
      bucket: System.fetch_env!("S3_BUCKET"),
      region: System.fetch_env!("AWS_REGION"),
      s3_prefix: options[:prefix] || System.get_env("S3_PREFIX", Atom.to_string(Mix.env())),
      limit: options[:limit] || :infinity,
      progress: fn report ->
        count = report.verified + report.skipped

        if rem(count, 100) == 0,
          do: Mix.shell().info("#{command}: processed=#{count} bytes=#{report.bytes}")
      end
    ]

    case Sentinel.MediaStorage.Transfer.run(mode, manifest, storage) do
      {:ok, report} -> Mix.shell().info("#{command}: #{inspect(report)}")
      {:error, report} -> Mix.raise("Media transfer stopped: #{inspect(report)}")
    end
  end

  defp execute(_, _),
    do:
      Mix.raise(
        "Use media.storage inventory|copy|verify|restore|reconcile|cleanup|pause|pause-status|resume"
      )

  defp json_value(value) when is_map(value),
    do: Map.new(value, fn {key, item} -> {key, json_value(item)} end)

  defp json_value(value) when is_list(value), do: Enum.map(value, &json_value/1)
  defp json_value(value) when is_tuple(value), do: value |> Tuple.to_list() |> json_value()
  defp json_value(value), do: value
end
