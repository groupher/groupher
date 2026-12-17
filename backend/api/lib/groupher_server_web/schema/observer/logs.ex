defmodule GroupherServerWeb.Schema.Observer.Logs do
  @moduledoc """
  在平台授权范围内公开业务日志及对应发现与证据。

      平台日志字段 -> Passport -> Logs Resolver
  """
  use Absinthe.Schema.Notation

  alias GroupherServer.Passport
  alias Passport.GateAction, as: Action
  alias GroupherServerWeb.Middleware, as: M
  alias GroupherServerWeb.Resolvers.Observer.Logs

  object :observer_logs_queries do
    @desc "平台业务日志"
    field :paged_platform_logs, :community_logs do
      arg(:filter, :community_log_filter)
      arg(:cursor, :string)
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_platform_read())
      resolve(&Logs.list/3)
    end

    @desc "平台业务日志"
    field :platform_log_stats, :community_log_stats do
      arg(:filter, :community_log_filter)
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_platform_read())
      resolve(&Logs.stats/3)
    end

    @desc "平台业务日志"
    field :platform_log, :community_log do
      arg(:filter, :community_log_filter)
      arg(:event_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_platform_read())
      resolve(&Logs.detail/3)
    end

    @desc "平台的诊断发现"
    field :paged_platform_findings, :community_findings do
      arg(:filter, :community_finding_filter)
      arg(:cursor, :string)
      arg(:first, :integer)
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_platform_read())
      resolve(&Logs.findings/3)
    end

    @desc "平台的诊断发现详情"
    field :platform_finding, :community_finding do
      arg(:finding_id, non_null(:id))
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_platform_read())
      resolve(&Logs.finding/3)
    end

    @desc "平台发现的诊断证据"
    field :platform_finding_evidence, :community_finding_evidence do
      arg(:finding_id, non_null(:id))
      arg(:filter, :community_finding_evidence_filter)
      arg(:snapshot_token, non_null(:string))
      arg(:cursor, :string)
      arg(:first, :integer)
      middleware(M.Authorize, :login)
      middleware(M.Passport, action: Action.logger_platform_read())
      resolve(&Logs.evidence/3)
    end
  end
end
