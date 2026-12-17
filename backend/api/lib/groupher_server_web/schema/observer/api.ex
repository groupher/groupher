defmodule GroupherServerWeb.Schema.Observer.Api do
  @moduledoc """
  API transport 与准入决定的独立只读视图。

      平台或社区字段 -> Passport -> API 查询 Resolver
  """
  use Absinthe.Schema.Notation

  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action
  alias GroupherServerWeb.Middleware, as: M
  alias GroupherServerWeb.Resolvers.Observer.Api

  enum :api_observation_type do
    value(:requests)
    value(:decisions)
  end

  input_object :api_observation_filter do
    field(:record_type, non_null(:api_observation_type))
    field(:after, non_null(:datetime))
    field(:before, non_null(:datetime))
    field(:request_id, :string)
  end

  object :api_observation do
    field(:request_id, :string)
    field(:occurred_at, non_null(:datetime))
    field(:duration_ms, :integer)
    field(:status, :integer)
    field(:action, :string)
    field(:result, :string)
    field(:reason, :string)
  end

  object :api_observations do
    field(:entries, non_null(list_of(non_null(:api_observation))))
    field(:total, non_null(:integer))
    field(:end_cursor, :string)
    field(:has_next_page, non_null(:boolean))
  end

  object :observer_api_queries do
    field :paged_platform_api_events, :api_observations do
      arg(:filter, non_null(:api_observation_filter))
      arg(:cursor, :string)
      arg(:first, :integer)
      middleware(M.Passport, action: Action.api_observer_platform_read())
      resolve(&Api.page/3)
    end

    field :paged_community_api_events, :api_observations do
      arg(:community, non_null(:string))
      arg(:filter, non_null(:api_observation_filter))
      arg(:cursor, :string)
      arg(:first, :integer)
      middleware(M.Passport, action: Action.api_observer_read())
      middleware(M.FrontDesk, :community)
      resolve(&Api.page/3)
    end
  end
end
