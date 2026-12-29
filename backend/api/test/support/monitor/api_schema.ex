defmodule GroupherServer.Test.MonitorApiSchema do
  @moduledoc false
  use Absinthe.Schema
  alias GroupherServerWeb.Middleware, as: M

  query do
    field :first, :string do
      meta(:open, true)
      arg(:community, non_null(:string))
      arg(:mood, :string, default_value: "ok")
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: "analysis.web.read")
      resolve(&GroupherServer.Test.MonitorApiResolver.run/3)
    end

    field :second, :string do
      meta(:open, true)
      arg(:community, non_null(:string))
      arg(:mood, :string, default_value: "ok")
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: "analysis.web.read")
      resolve(&GroupherServer.Test.MonitorApiResolver.run/3)
    end

    field :third, :string do
      meta(:open, true)
      arg(:community, non_null(:string))
      arg(:mood, :string, default_value: "ok")
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: "analysis.web.read")
      resolve(&GroupherServer.Test.MonitorApiResolver.run/3)
    end
  end

  def middleware(chain, field, object) do
    # 直接引用业务 Schema，确保编译期展开最新的根守卫。
    GroupherServerWeb.Schema.middleware(chain, field, object)
  end

  defdelegate context(context), to: GroupherServerWeb.Schema
  defdelegate plugins(), to: GroupherServerWeb.Schema
end
