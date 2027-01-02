# CI 只在本轮新建的模板库调用既有 LiteHome 公共 Seed，保留真实创建及发布流水线。
true = System.get_env("GITHUB_ACTIONS") == "true"
true = System.get_env("CI") == "true"
:dev = Mix.env()
config = GroupherServer.Repo.config()
"127.0.0.1" = config[:hostname]
"groupher_compilation_dev" = config[:database]
5432 = config[:port]

import Ecto.Query
false = GroupherServer.Repo.exists?(from(c in GroupherServer.CMS.Model.Community, where: c.slug == "home"))
{:ok, _} = GroupherServer.CMS.Seeds.HomeObservation.checkpoint()
started = System.monotonic_time(:millisecond)
{:ok, %{slug: "home"}} = GroupherServer.Seed.Home.Prepare.run()
{:ok, _} = GroupherServer.CMS.Seeds.HomeObservation.checkpoint()
IO.puts(Jason.encode!(%{event: "home-preparation-returned", elapsedMs: System.monotonic_time(:millisecond) - started}))
