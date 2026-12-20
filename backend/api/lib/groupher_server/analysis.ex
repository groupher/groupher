defmodule GroupherServer.Analysis do
  @moduledoc """
  Platform analysis context.

  Analysis groups product-facing metrics and trend DTOs by data source and
  domain dimension. `ArticleInsights` owns Groupher business metric trends;
  `Web` owns the external Web Analytics provider boundary.

  Business position:

      Application caller
        -> Analysis
        -> domain / infrastructure boundary
  """

  alias __MODULE__.Contribution
  alias __MODULE__.ArticleInsights

  @doc """
  检查完成周的累计修正工作。

  ## Examples

      Analysis.interaction_repair_pending?()
  """
  defdelegate interaction_repair_pending?(),
    to: GroupherServer.Analysis.InteractionCheckpoints,
    as: :pending?

  @doc """
  推进有界的互动累计检查点修正。

  ## Examples

      Analysis.repair_interactions()
  """
  defdelegate repair_interactions(),
    to: GroupherServer.Analysis.InteractionCheckpoints,
    as: :repair

  @doc """
  在可靠互动消费者事务中登记动作并聚合。

  ## Examples

      Analysis.record_interactions(events)
  """
  defdelegate record_interactions(events),
    to: GroupherServer.Analysis.InteractionAggregation,
    as: :record

  @doc """
  身份脱离时取得独立于账号身份的单篇历史参与标识。

  ## Examples

      Analysis.interaction_participant_key(article.id, user.id)
  """
  defdelegate interaction_participant_key(article_id, user_id),
    to: GroupherServer.Analysis.Participation,
    as: :participant_key

  @doc """
  Groups a public source's effective interactions by account for authorized directory readers.

  ## Examples

      Analysis.current_interaction_users(community.id, {:comment, :doc, comment.id})
  """
  defdelegate current_interaction_users(community_id, source),
    to: __MODULE__.Participation.Current,
    as: :users

  @doc """
  Rebuilds one Community contribution cache from a stable id.

  ## Examples

      Analysis.contribution_refresh_community(community_id)
  """
  defdelegate contribution_refresh_community(community_id),
    to: GroupherServer.Analysis.Contribution.Effects,
    as: :refresh_community

  @doc """
  Records contribution facts for the supplied user or community subject.

  ## Examples

      Analysis.make_contribution(user)
  """
  defdelegate make_contribution(subject), to: Contribution

  @doc """
  Records a dated comment contribution in the caller's event transaction.

  ## Examples

      Analysis.record_comment_in_transaction(actor_id, event_date)
  """
  defdelegate record_comment_in_transaction(user_id, date), to: Contribution

  @doc """
  Refreshes the user's contribution cache after the event transaction commits.

  ## Examples

      Analysis.revalidate_comment_user(actor_id)
  """
  defdelegate revalidate_comment_user(user_id), to: Contribution

  @doc """
  Returns the contribution digest associated with the supplied subject.

  ## Examples

      Analysis.list_contributions_digest(user)
  """
  defdelegate list_contributions_digest(subject), to: Contribution

  @doc """
  Returns an authorized hourly business trend for one Article.

  ## Examples

      Analysis.article_insights(article, viewer, metrics: [:views])
  """
  defdelegate article_insights(article, viewer, opts \\ []), to: ArticleInsights, as: :trend

  @doc """
  Delegates GroupherServer.Analysis.ArticleInsights.trend_by_public_filter/3 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.article_insights_trend_by_public_filter(...)
  """
  defdelegate article_insights_trend_by_public_filter(arg1, arg2, arg3),
    to: GroupherServer.Analysis.ArticleInsights,
    as: :trend_by_public_filter

  @doc """
  Delegates GroupherServer.Analysis.Web.provision_community_on_create/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_provision_community_on_create(...)
  """
  defdelegate web_provision_community_on_create(arg1),
    to: GroupherServer.Analysis.Web,
    as: :provision_community_on_create

  @doc """
  Delegates GroupherServer.Analysis.Web.provision_community/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_provision_community(...)
  """
  defdelegate web_provision_community(arg1),
    to: GroupherServer.Analysis.Web,
    as: :provision_community

  @doc """
  Resolves Post metric attribution before the producer takes its target row lock.

  ## Examples

      {:ok, context} = Analysis.metric_event_prepare_post_action(post.id, community.id, actor.id, :upvote)
  """
  defdelegate metric_event_prepare_post_action(article_id, community_id, user_id, action),
    to: GroupherServer.Analysis.MetricEvent,
    as: :prepare_post_action

  @doc """
  Appends the Post vote snapshot using its prepared attribution.

  ## Examples

      Analysis.metric_event_append_post_upvote(context, :add, operation_ref, vote.id, projection)
  """
  defdelegate metric_event_append_post_upvote(
                context,
                operation,
                operation_ref,
                fact_id,
                projection
              ),
              to: GroupherServer.Analysis.MetricEvent,
              as: :append_post_upvote

  @doc """
  Delegates Analysis.MetricEvent.append_article_action/3 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.metric_event_append_article_action(...)
  """
  defdelegate metric_event_append_article_action(arg1, arg2, arg3),
    to: GroupherServer.Analysis.MetricEvent,
    as: :append_article_action

  @doc """
  Delegates Analysis.MetricEvent.append_article_action/4 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.metric_event_append_article_action(...)
  """
  defdelegate metric_event_append_article_action(arg1, arg2, arg3, arg4),
    to: GroupherServer.Analysis.MetricEvent,
    as: :append_article_action

  @doc """
  Delegates Analysis.MetricEvent.append/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.metric_event_append(...)
  """
  defdelegate metric_event_append(arg1), to: GroupherServer.Analysis.MetricEvent, as: :append

  @doc """
  Reassigns Analysis facts owned by a moved ArticleBinding.

  ## Examples

      Analysis.metric_event_reassign_binding(binding_id, destination_community_id)
  """
  defdelegate metric_event_reassign_binding(binding_id, community_id),
    to: GroupherServer.Analysis.MetricEvent,
    as: :reassign_binding

  @doc """
  Locks Analysis binding attribution before a binding move or merge.

  ## Examples

      Analysis.lock_metric_binding_changes()
  """
  defdelegate lock_metric_binding_changes(),
    to: GroupherServer.Analysis.MetricArchive,
    as: :lock_binding_changes!

  @doc """
  Merges Analysis facts into an existing destination ArticleBinding.

  ## Examples

      Analysis.metric_event_merge_binding(source_binding_id, destination_binding_id, community_id)
  """
  defdelegate metric_event_merge_binding(source_binding_id, destination_binding_id, community_id),
    to: GroupherServer.Analysis.MetricEvent,
    as: :merge_binding

  @doc """
  Delegates Analysis.Aggregator.drain/0 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.aggregator_drain(...)
  """
  defdelegate aggregator_drain(), to: GroupherServer.Analysis.Aggregator, as: :drain

  @doc """
  Delegates Analysis.Aggregator.drain/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.aggregator_drain(...)
  """
  defdelegate aggregator_drain(arg1), to: GroupherServer.Analysis.Aggregator, as: :drain

  @doc """
  Delegates Analysis.Aggregator.drain/2 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.aggregator_drain(...)
  """
  defdelegate aggregator_drain(arg1, arg2), to: GroupherServer.Analysis.Aggregator, as: :drain

  @doc """
  Delegates Analysis.Config.aggregation_snooze_seconds/0 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.config_aggregation_snooze_seconds(...)
  """
  defdelegate config_aggregation_snooze_seconds(),
    to: GroupherServer.Analysis.Config,
    as: :aggregation_snooze_seconds

  @doc """
  Delegates Analysis.Maintenance.metrics/0 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.maintenance_metrics(...)
  """
  defdelegate maintenance_metrics(), to: GroupherServer.Analysis.Maintenance, as: :metrics

  @doc """
  Delegates Analysis.Maintenance.delete_expired/0 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.maintenance_delete_expired(...)
  """
  defdelegate maintenance_delete_expired(),
    to: GroupherServer.Analysis.Maintenance,
    as: :delete_expired

  @doc """
  Delegates Analysis.Config.retention_snooze_seconds/0 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.config_retention_snooze_seconds(...)
  """
  defdelegate config_retention_snooze_seconds(),
    to: GroupherServer.Analysis.Config,
    as: :retention_snooze_seconds

  @doc """
  Delegates Analysis.Web.summary/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_summary(...)
  """
  defdelegate web_summary(arg1), to: GroupherServer.Analysis.Web, as: :summary

  @doc """
  Delegates Analysis.Web.summary/2 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_summary(...)
  """
  defdelegate web_summary(arg1, arg2), to: GroupherServer.Analysis.Web, as: :summary

  @doc """
  Delegates Analysis.Web.tracking_website_id/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_tracking_website_id(...)
  """
  defdelegate web_tracking_website_id(arg1),
    to: GroupherServer.Analysis.Web,
    as: :tracking_website_id

  @doc """
  Delegates Analysis.Web.visitor_location_map/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_visitor_location_map(...)
  """
  defdelegate web_visitor_location_map(arg1),
    to: GroupherServer.Analysis.Web,
    as: :visitor_location_map

  @doc """
  Delegates Analysis.Web.trends_overview/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_trends_overview(...)
  """
  defdelegate web_trends_overview(arg1), to: GroupherServer.Analysis.Web, as: :trends_overview

  @doc """
  Delegates Analysis.Web.trends_overview/2 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_trends_overview(...)
  """
  defdelegate web_trends_overview(arg1, arg2),
    to: GroupherServer.Analysis.Web,
    as: :trends_overview

  @doc """
  Delegates Analysis.Web.active_for_dashboard/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.active_web_visitors_for_dashboard(...)
  """
  defdelegate active_web_visitors_for_dashboard(arg1),
    to: GroupherServer.Analysis.Web,
    as: :active_for_dashboard

  @doc """
  Delegates Analysis.Web.trend_pages/3 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_page_trends(...)
  """
  defdelegate web_page_trends(arg1, arg2, arg3),
    to: GroupherServer.Analysis.Web,
    as: :trend_pages

  @doc """
  Delegates Analysis.Web.trend_sources/3 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_source_trends(...)
  """
  defdelegate web_source_trends(arg1, arg2, arg3),
    to: GroupherServer.Analysis.Web,
    as: :trend_sources

  @doc """
  Delegates Analysis.Web.trend_environment/3 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_environment_trends(...)
  """
  defdelegate web_environment_trends(arg1, arg2, arg3),
    to: GroupherServer.Analysis.Web,
    as: :trend_environment

  @doc """
  Delegates Analysis.Web.trend_location/3 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_location_trends(...)
  """
  defdelegate web_location_trends(arg1, arg2, arg3),
    to: GroupherServer.Analysis.Web,
    as: :trend_location

  @doc """
  Delegates Analysis.Web.trend_traffic/1 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_traffic_trends(...)
  """
  defdelegate web_traffic_trends(arg1), to: GroupherServer.Analysis.Web, as: :trend_traffic

  @doc """
  Delegates Analysis.Web.trend_traffic/2 through the Analysis Context boundary.

  ## Examples

      iex> GroupherServer.Analysis.web_traffic_trends(...)
  """
  defdelegate web_traffic_trends(arg1, arg2),
    to: GroupherServer.Analysis.Web,
    as: :trend_traffic

  @doc """
  Returns period participation counts at an authorized article path.

  ## Examples

      Analysis.article_participation(path, viewer, %{scope: :binding, from: start, to: finish})
  """
  defdelegate article_participation(path, viewer, opts),
    to: __MODULE__.ParticipationQuery,
    as: :counts

  @doc """
  Returns only currently disclosable account associations at an authorized path.

  ## Examples

      Analysis.article_interaction_members(path, owner, %{scope: :article, from: start, to: finish})
  """
  defdelegate article_interaction_members(path, viewer, opts),
    to: __MODULE__.ParticipationQuery,
    as: :members

  @doc """
  Resolves public participation for a batch of already visible articles.

  ## Examples

      Analysis.public_participation_summaries([], [post.id, blog.id])
  """
  def public_participation_summaries(_config, ids) do
    __MODULE__.Participation.public_summaries(ids)
  end
end
