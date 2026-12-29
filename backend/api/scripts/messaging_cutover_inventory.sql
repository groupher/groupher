-- #770 补充盘点。先核验测试库的归属、候选版本、已停用和无在途写进程。
-- psql -X -h 127.0.0.1 -p 5432 -d <owned-test-db> -v expected_db=<owned-test-db> -f scripts/messaging_cutover_inventory.sql
-- 提及旧载荷与互动专用队列继续用 mention_cutover_inventory.sql / interaction_notification_drain.sql。
\set ON_ERROR_STOP on
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL statement_timeout = '20s';
SET LOCAL lock_timeout = '2s';
SET LOCAL search_path = pg_catalog;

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

SELECT current_database() AS database_name, transaction_timestamp() AS snapshot_at,
       current_setting('transaction_read_only') AS read_only;

-- 统一展示证据来自持久原键，不能由任务 completed 或当前关系推断。
WITH source_events AS (
  SELECT e.*, CASE WHEN e.type IN ('user_followed', 'user_unfollowed') THEN 'follow'
                   WHEN e.type = 'cms_request_recorded' THEN 'request'
                   WHEN e.type IN ('ticket_noticed', 'ticket_notice_rechecked', 'ticket_notice_basis') THEN 'ticket'
                   WHEN e.type IN ('post_comment_noticed', 'post_comment_notice_rechecked',
                                   'post_comment_review_page', 'post_comment_started',
                                   'post_comment_opened', 'doc_comment_notice_deferred') THEN 'comment'
                   WHEN e.type IN ('article_edit_mention_recorded', 'article_edit_mention_retracted',
                                   'article_edit_mention_waiting') THEN 'article_edit'
              END AS source
  FROM public.event_hub_events e
  WHERE e.type IN ('user_followed', 'user_unfollowed', 'cms_request_recorded',
                   'ticket_noticed', 'ticket_notice_rechecked', 'ticket_notice_basis',
                   'post_comment_noticed', 'post_comment_notice_rechecked',
                   'post_comment_review_page', 'post_comment_started', 'post_comment_opened',
                   'doc_comment_notice_deferred', 'article_edit_mention_recorded',
                   'article_edit_mention_retracted', 'article_edit_mention_waiting')
), basis AS (
  SELECT e.id, e.type, e.source,
         coalesce(original.payload, e.payload) AS data,
         CASE WHEN e.type IN ('ticket_notice_rechecked','post_comment_notice_rechecked',
                              'article_edit_mention_retracted') THEN original.id IS NOT NULL
              WHEN e.type = 'user_unfollowed' THEN follow_original.id IS NOT NULL
              ELSE true END AS origin_matches
  FROM source_events e
  LEFT JOIN source_events original
    ON e.payload->>'origin_ref' = original.id::text
   AND original.type = CASE e.type WHEN 'ticket_notice_rechecked' THEN 'ticket_noticed'
                                    WHEN 'post_comment_notice_rechecked' THEN 'post_comment_noticed'
                                    WHEN 'article_edit_mention_retracted' THEN 'article_edit_mention_recorded' END
   AND (e.causation_id IS NULL OR original.id = e.causation_id)
   AND (e.type = 'article_edit_mention_retracted'
        OR e.payload->>'recipient_id' = original.payload->>'recipient_id')
  LEFT JOIN source_events follow_original
    ON e.type = 'user_unfollowed' AND follow_original.type = 'user_followed'
   AND e.business_key = follow_original.business_key
   AND e.payload->>'recipient' = follow_original.payload->>'recipient'
   AND e.payload->>'actor' = follow_original.payload->>'actor'
), source_keys AS (
  SELECT id, origin_matches,
         CASE source WHEN 'follow' THEN data->>'recipient' ELSE data->>'recipient_id' END AS recipient_ref,
         CASE WHEN source = 'follow' THEN 'none'
              WHEN source = 'request' AND data->>'request_type' = 'community_admin' THEN 'community'
              WHEN source = 'request' AND data->>'request_type' = 'article_co_author' THEN 'shared'
              ELSE 'binding' END AS scope_type,
         CASE WHEN source = 'follow' OR data->>'request_type' = 'article_co_author' THEN '0'
              ELSE data->>'scope_ref' END AS scope_ref,
         CASE WHEN source = 'article_edit' THEN 'edit'
              WHEN source = 'comment' AND data->>'occurrence_ref' <> data->>'comment_id' THEN 'edit'
              ELSE source END AS occurrence_type,
         CASE WHEN source = 'follow' THEN data->>'relation_ref'
              WHEN source = 'ticket' AND type <> 'ticket_notice_basis'
                THEN (data->>'action') || ':' || (data->>'occurrence_ref')
              WHEN source = 'request'
                THEN (data->>'request_type') || ':' || (data->>'request_id') || ':' ||
                     (data->>'revision') || ':' || (data->>'event_type')
              WHEN type IN ('post_comment_noticed', 'post_comment_notice_rechecked',
                            'article_edit_mention_recorded', 'article_edit_mention_retracted')
                THEN data->>'occurrence_ref' END AS occurrence_ref
  FROM basis
), facts AS (
  SELECT key.id, key.origin_matches, key.occurrence_ref,
         CASE WHEN source.type = 'doc_comment_notice_deferred' THEN
                CASE WHEN source.payload->>'expires_at' IS NULL THEN 'waiting_without_deadline'
                     WHEN source.payload->>'expires_at' !~ '^[0-9]{1,18}$' THEN 'deadline_unverified'
                     WHEN (source.payload->>'expires_at')::bigint <= extract(epoch FROM transaction_timestamp())
                       THEN 'waiting_deadline_elapsed'
                     ELSE 'waiting_with_deadline' END
              WHEN n.withdrawn_at IS NOT NULL THEN 'withdrawn'
              WHEN EXISTS (SELECT 1 FROM messaging.message_members m WHERE m.notice_id = n.id)
                THEN 'member_history'
              WHEN n.id IS NOT NULL THEN 'fact_without_member'
              WHEN key.occurrence_ref IS NULL THEN 'non_delivery_source'
              ELSE 'no_matching_fact' END AS delivery
  FROM source_keys key
  JOIN source_events source ON source.id = key.id
  LEFT JOIN messaging.notice_facts n ON key.origin_matches
   AND n.occurrence_type = key.occurrence_type AND n.occurrence_ref = key.occurrence_ref
   AND n.scope_type = key.scope_type AND n.scope_ref::text = key.scope_ref
   AND n.recipient_id::text = key.recipient_ref
), outbox_key AS (
  SELECT o.*, CASE
           WHEN o.event = 'comment.inbox_delivery' AND o.resource_type = 'comment_notice'
             AND regexp_replace(o.worker, '^Elixir\.', '') = 'GroupherServer.Jobs.CMSMentionNotifier'
             AND o.resource_id = e.id::text
             AND e.type IN ('post_comment_noticed','post_comment_notice_rechecked','post_comment_review_page')
             AND e.expected_routes->>'unused_reason' = '原事务已登记评论 Outbox' THEN e.id
           WHEN o.event = 'ticket.inbox_delivery' AND o.resource_type = 'ticket'
             AND regexp_replace(o.worker, '^Elixir\.', '') = 'GroupherServer.Jobs.CMSOutboxTicket'
             AND o.data->>'origin_type' = e.type
             AND e.expected_routes->>'unused_reason' = '原事务已登记 Ticket Outbox'
             AND ((e.type = 'ticket_noticed' AND o.resource_id = e.payload->>'ticket_ref')
                  OR (e.type = 'ticket_notice_rechecked' AND o.resource_id = b.data->>'ticket_ref'
                      AND b.origin_matches)) THEN e.id
         END AS source_id
  FROM cms.outbox_events o
  LEFT JOIN source_events e ON o.data->>'origin_ref' = e.id::text
    AND o.operation_ref = e.operation_ref AND e.payload_version = 1
    AND o.contract_version = 1
    AND o.dedupe_key = 'v1:' || encode(sha256(convert_to('v1i1:1s36:' || e.id::text, 'UTF8')), 'hex')
  LEFT JOIN basis b ON b.id = e.id
  WHERE o.event IN ('comment.inbox_delivery','ticket.inbox_delivery','ticket.notification',
                    'article.co_author_request','community.admin_request','mention.notify',
                    'comment.post_created','comment.replied','comment.updated')
), request_keys AS (
  -- 按原请求 ID、原 revision、操作和冻结收件人对账。只读取请求所属社区，不读当前名单。
  SELECT o.id,
         CASE WHEN o.event = 'community.admin_request' THEN 'community' ELSE 'shared' END AS scope_type,
         CASE WHEN o.event = 'community.admin_request' THEN request.community_id::text ELSE '0' END AS scope_ref,
         (o.data->>'request_type') || ':' || o.resource_id || ':' ||
           (o.data->>'request_revision') || ':' || (o.data->>'event_type') AS occurrence_ref,
         o.data->>'recipient_id' AS recipient_ref
  FROM outbox_key o
  LEFT JOIN cms.community_admin_requests request
    ON o.event = 'community.admin_request' AND request.id::text = o.resource_id
  WHERE o.contract_version = 1 AND o.operation_ref IS NOT NULL
    AND o.resource_id = o.data->>'request_id'
    AND o.data->>'recipient_id' ~ '^[1-9][0-9]*$'
    AND o.data->>'request_revision' ~ '^[1-9][0-9]*$'
    AND o.data->>'event_type' IN ('created','decided','cancelled','expired')
    AND o.dedupe_key = 'v1:' || encode(sha256(convert_to(
      'v1i1:4s' || octet_length(o.resource_id) || ':' || o.resource_id ||
      'i' || octet_length(o.data->>'request_revision') || ':' || (o.data->>'request_revision') ||
      'a' || octet_length(o.data->>'event_type') || ':' || (o.data->>'event_type') ||
      'i' || octet_length(o.data->>'recipient_id') || ':' || (o.data->>'recipient_id'), 'UTF8')), 'hex')
    AND ((o.event = 'community.admin_request' AND o.resource_type = 'community_admin_request'
          AND o.data->>'request_type' = 'community_admin' AND request.id IS NOT NULL)
         OR (o.event = 'article.co_author_request' AND o.resource_type = 'article_co_author_request'
             AND o.data->>'request_type' = 'article_co_author' AND o.data ? 'article_id'))
), report AS (
  SELECT e.source, e.type AS event_type,
         coalesce(w.listener_key, 'source') AS transport,
         CASE WHEN NOT f.origin_matches THEN 'unproven_origin'
              WHEN f.occurrence_ref IS NULL THEN 'control_fact'
              ELSE 'recorded_origin' END AS proof,
         CASE WHEN w.status = 'claimed' AND w.lease_until IS NULL THEN 'lease_unverified'
              WHEN w.status = 'claimed' AND w.lease_until <= transaction_timestamp() THEN 'expired_lease'
              WHEN w.status = 'pending' AND w.available_at > transaction_timestamp() THEN 'backoff'
              WHEN w.status IS NOT NULL THEN w.status
              WHEN e.dispatch_status = 'pending' THEN 'undispatched'
              WHEN e.dispatch_status = 'failed' THEN 'dispatch_failed'
              WHEN e.expected_routes ? 'listeners' THEN 'handed_off_no_retained_work'
              WHEN e.expected_routes->>'unused_reason' IN ('原事务已登记评论 Outbox', '原事务已登记 Ticket Outbox')
                   AND NOT EXISTS (SELECT 1 FROM outbox_key o WHERE o.source_id = e.id)
                THEN 'missing_or_pruned_outbox'
              ELSE 'source_only' END AS phase,
         f.delivery,
         coalesce(w.last_error_code, e.last_error_code) AS error_code,
         coalesce(w.completed_at, e.dispatched_at) AS last_ack
  FROM source_events e
  JOIN facts f ON f.id = e.id
  LEFT JOIN public.event_hub_work_items w ON w.event_id = e.id
  UNION ALL
  SELECT CASE WHEN o.event LIKE 'ticket.%' THEN 'ticket'
              WHEN o.event IN ('article.co_author_request','community.admin_request') THEN 'request'
              ELSE 'comment' END, o.event, 'cms_outbox',
         CASE WHEN r.id IS NOT NULL THEN 'frozen_outbox_key'
              WHEN o.source_id IS NOT NULL THEN 'linked_outbox'
              WHEN o.event IN ('comment.inbox_delivery','ticket.inbox_delivery',
                               'article.co_author_request','community.admin_request') THEN 'unproven_origin'
              WHEN o.event IN ('ticket.notification','mention.notify') THEN 'legacy_isolate'
              ELSE 'mixed_work_needs_inventory' END,
         CASE WHEN o.status = 'executing' AND
                   (o.locked_at IS NULL OR o.locked_at <= transaction_timestamp() - interval '120 seconds')
                THEN 'expired_lease'
              WHEN o.status IN ('pending','failed') AND o.available_at > transaction_timestamp()
                THEN 'backoff'
              ELSE o.status END,
         CASE WHEN o.source_id IS NOT NULL THEN f.delivery
              WHEN r.id IS NULL THEN 'unverified'
              WHEN n.withdrawn_at IS NOT NULL THEN 'withdrawn'
              WHEN EXISTS (SELECT 1 FROM messaging.message_members m WHERE m.notice_id = n.id)
                THEN 'member_history'
              WHEN n.id IS NOT NULL THEN 'fact_without_member'
              ELSE 'no_matching_fact' END,
         o.last_error_code, o.completed_at
  FROM outbox_key o
  LEFT JOIN facts f ON f.id = o.source_id
  LEFT JOIN request_keys r ON r.id = o.id
  LEFT JOIN messaging.notice_facts n ON n.occurrence_type = 'request'
   AND n.occurrence_ref = r.occurrence_ref AND n.recipient_id::text = r.recipient_ref
   AND n.scope_type = r.scope_type AND n.scope_ref::text = r.scope_ref
)
SELECT source, event_type, transport, proof, phase, delivery,
       CASE WHEN error_code ~ '^[a-z][a-z0-9_]{0,79}$' THEN error_code
            WHEN error_code IS NOT NULL THEN 'redacted' END AS failure,
       count(*) AS rows, max(last_ack) AS last_transport_ack
FROM report
GROUP BY 1, 2, 3, 4, 5, 6, 7
ORDER BY 1, 2, 3, 4, 5, 6, 7;

-- Oban 只是唤醒；孤立任务既不补发，也不能以 Job 完成代表通知交付。
WITH selected_jobs AS (
  SELECT j.*, regexp_replace(j.worker, '^Elixir\.', '') AS normalized_worker
  FROM public.oban_jobs j
  WHERE regexp_replace(j.worker, '^Elixir\.', '') IN (
    'GroupherServer.Jobs.CMSMentionNotifier', 'GroupherServer.Jobs.CMSOutboxTicket',
    'GroupherServer.Jobs.CMSOutboxAdminRequest', 'GroupherServer.Jobs.CMSOutboxArticleCoAuthor'
  )
)
SELECT j.normalized_worker, j.state, coalesce(o.event, 'unknown') AS event_type,
       CASE WHEN o.id IS NULL THEN 'unmatched'
            WHEN j.normalized_worker <> regexp_replace(o.worker, '^Elixir\.', '') THEN 'worker_mismatch'
            ELSE 'linked_wakeup' END AS route,
       count(*) AS jobs, max(j.attempted_at) AS latest_attempt,
       max(j.completed_at) AS last_job_ack
FROM selected_jobs j
LEFT JOIN cms.outbox_events o ON o.id::text = j.args->>'event_id'
GROUP BY 1, 2, 3, 4 ORDER BY 1, 2, 3, 4;

-- 旧关注任务只有双方身份，任何队列状态都不能恢复原关系发生。
SELECT args->>'type' AS legacy_follow, state, count(*) AS jobs,
       max(attempted_at) AS latest_attempt, max(completed_at) AS last_job_ack
FROM public.oban_jobs
WHERE worker IN ('GroupherServer.Jobs.AccountEvent','Elixir.GroupherServer.Jobs.AccountEvent')
  AND args->>'type' IN ('follow','undo_follow')
GROUP BY 1, 2 ORDER BY 1, 2;
ROLLBACK;
