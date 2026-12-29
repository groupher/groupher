-- 在独立归属清单核对精确 test 库后，通过 psql -X -h 127.0.0.1 -p 5432
-- -d <独立库> -v expected_db=<独立库> -f scripts/notification_legacy_inventory.sql 运行。
\set ON_ERROR_STOP on
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL statement_timeout = '15s';

SELECT current_database() = :'expected_db'
       AND current_database() <> 'groupher_server_test'
       AND current_database() LIKE 'groupher\_%\_test' ESCAPE '\'
       AND inet_server_addr() = inet '127.0.0.1'
       AND inet_server_port() = 5432 AS isolated_target
\gset
\if :isolated_target
\else
  \echo Refusing a database outside the exact local test target.
  SELECT 1 / 0;
\endif

WITH outbox AS (
  SELECT o.id, o.event, o.status::text AS state, o.locked_at, o.available_at,
         CASE
           WHEN o.event = 'mention.notify' THEN 'legacy_mention_unverified'
           WHEN o.resource_type = 'comment_notice' AND o.data->>'origin_ref' = o.resource_id
             AND e.operation_ref = o.operation_ref AND e.payload_version = 1
             AND e.type IN ('post_comment_noticed', 'post_comment_notice_rechecked', 'post_comment_review_page')
             AND e.expected_routes->>'unused_reason' = '原事务已登记评论 Outbox'
           THEN 'comment_original_ref'
           ELSE 'comment_unverified'
         END AS category
  FROM cms.outbox_events o
  LEFT JOIN public.event_hub_events e ON e.id = CASE
    WHEN o.event = 'comment.inbox_delivery'
      AND o.resource_id ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
    THEN o.resource_id::uuid
  END
  WHERE o.event IN ('mention.notify', 'comment.inbox_delivery')
), inventory AS (
  SELECT 'oban' AS layer, j.id::text AS ref,
         CASE
           WHEN j.worker IN ('GroupherServer.Jobs.AccountEvent', 'Elixir.GroupherServer.Jobs.AccountEvent')
             THEN 'legacy_account_unverified'
           ELSE coalesce(o.category, 'mention_job_unresolved')
         END AS category,
         j.state::text AS state,
         CASE j.state::text
           WHEN 'executing' THEN 'in_flight'
           WHEN 'retryable' THEN 'failed_waiting'
           WHEN 'discarded' THEN 'failed_terminal'
           WHEN 'cancelled' THEN 'cancelled_not_delivered'
           WHEN 'completed' THEN 'job_result_only'
           ELSE 'waiting'
         END AS disposition
  FROM public.oban_jobs j
  LEFT JOIN outbox o ON o.id = CASE
    WHEN j.args->>'event_id' ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
    THEN (j.args->>'event_id')::uuid
  END
  WHERE j.worker IN
          ('GroupherServer.Jobs.AccountEvent', 'Elixir.GroupherServer.Jobs.AccountEvent',
           'GroupherServer.Jobs.CMSMentionNotifier', 'Elixir.GroupherServer.Jobs.CMSMentionNotifier')

  UNION ALL

  SELECT 'outbox', o.id::text, o.category, o.state,
         CASE
           WHEN o.state = 'executing' AND o.locked_at IS NULL THEN 'in_flight_unknown_lease'
           WHEN o.state = 'executing' AND o.locked_at <= transaction_timestamp() - interval '120 seconds'
             THEN 'expired_not_drained'
           WHEN o.state = 'executing' THEN 'in_flight'
           WHEN o.state = 'failed' THEN 'failed_waiting'
           WHEN o.state = 'dead' THEN 'failed_terminal'
           WHEN o.state = 'completed' AND o.category = 'comment_original_ref' THEN 'source_completed'
           WHEN o.state = 'completed' THEN 'unverified_result'
           WHEN o.available_at > transaction_timestamp() THEN 'backoff'
           ELSE 'waiting'
         END
  FROM outbox o

  UNION ALL

  SELECT 'event_hub', w.id::text, w.listener_key, w.status::text,
         CASE
           WHEN w.status::text = 'claimed' AND w.lease_until IS NULL THEN 'in_flight_unknown_lease'
           WHEN w.status::text = 'claimed' AND w.lease_until <= transaction_timestamp()
             THEN 'expired_not_drained'
           WHEN w.status::text = 'claimed' THEN 'in_flight'
           WHEN w.status::text = 'failed' THEN 'failed_terminal'
           WHEN w.status::text = 'completed' THEN 'source_completed'
           WHEN w.available_at > transaction_timestamp() THEN 'backoff'
           ELSE 'waiting'
         END
  FROM public.event_hub_work_items w
  WHERE w.listener_key IN ('follow_notice', 'post_comment_notice', 'post_comment_review')

  UNION ALL

  SELECT 'event_hub_source', e.id::text, e.type, e.dispatch_status::text,
         CASE
           WHEN e.dispatch_status::text = 'failed' THEN 'failed_waiting'
           WHEN e.available_at > transaction_timestamp() THEN 'backoff'
           ELSE 'waiting'
         END
  FROM public.event_hub_events e
  WHERE e.type IN ('user_followed', 'user_unfollowed', 'post_comment_noticed',
                   'post_comment_notice_rechecked', 'post_comment_review_page')
    AND e.dispatch_status::text IN ('pending', 'failed')
)
SELECT layer, ref, category, state, disposition,
       count(*) OVER (PARTITION BY layer, category, state, disposition) AS group_count
FROM inventory
ORDER BY layer, category, disposition, ref;
ROLLBACK;
