# Database queries and native image encoding can exceed ExUnit's 100 ms default under load.
ExUnit.start(assert_receive_timeout: 1_000)
Ecto.Adapters.SQL.Sandbox.mode(Sentinel.Repo, :manual)
