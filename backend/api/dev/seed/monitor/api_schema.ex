defmodule GroupherServer.Seed.MonitorApiSchema do
  @moduledoc "仅本地 seed 的受控三根字段执行样本，不挂载公共路由。"
  use Absinthe.Schema
  alias GroupherServerWeb.Middleware, as: M

  query do
    field :first, :string do
      meta(:public_contract, true)
      meta(:public_profile, :reporting)
      arg(:community, non_null(:string))
      arg(:mood, :string, default_value: "ok")
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: "analysis.web.read")
      resolve(&GroupherServer.Seed.MonitorApiResolver.run/3)
    end

    field :second, :string do
      meta(:public_contract, true)
      meta(:public_profile, :reporting)
      arg(:community, non_null(:string))
      arg(:mood, :string, default_value: "ok")
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: "analysis.web.read")
      resolve(&GroupherServer.Seed.MonitorApiResolver.run/3)
    end

    field :third, :string do
      meta(:public_contract, true)
      meta(:public_profile, :reporting)
      arg(:community, non_null(:string))
      arg(:mood, :string, default_value: "ok")
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: "analysis.web.read")
      resolve(&GroupherServer.Seed.MonitorApiResolver.run/3)
    end
  end

  defdelegate middleware(chain, field, object), to: GroupherServerWeb.Schema
  defdelegate context(context), to: GroupherServerWeb.Schema
  defdelegate plugins(), to: GroupherServerWeb.Schema
end
