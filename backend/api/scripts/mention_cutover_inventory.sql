\set ON_ERROR_STOP on
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL statement_timeout = '30s';
SET LOCAL lock_timeout = '2s';
SELECT current_database() AS database_name, transaction_timestamp() AS snapshot_at,
       current_setting('transaction_read_only') AS read_only;

-- 固定名单，缺表单列。只输出数量，禁止将不存在的表解释为空表。
SELECT format('SELECT %L AS relation_name, %s AS row_count', name,
              CASE WHEN to_regclass('cms.' || name) IS NULL THEN 'NULL::bigint'
                   ELSE format('(SELECT count(*) FROM cms.%I)', name) END)
FROM unnest(ARRAY['mention_endpoints','mention_sets','mention_occurrences',
                  'mention_current_edges','mention_sync_states','mentions_graph_state',
                  'mention_relations','mention_receipts']) AS names(name)
\gexec

-- 旧格式按标记识别，实例格式只表示候选。无标记和混合格式保留人工核对。
WITH candidates AS (
  SELECT event, status, locked_at IS NOT NULL AS locked, wakeup_pending,
         projections_applied_at IS NOT NULL AS projected,
         CASE WHEN event = 'comment.post_created' THEN data->'mention_notification'
              ELSE data END AS notice
  FROM cms.outbox_events
  WHERE event IN ('mention.notify', 'comment.post_created')
), classified AS (
  SELECT event, status, locked, wakeup_pending, projected,
         CASE
           WHEN event = 'comment.post_created' AND notice = 'null'::jsonb THEN 'none'
           WHEN notice ? 'instance_ids' AND notice ?| ARRAY['source_endpoint_id','published_revision_identity','notify_user_ids'] THEN 'mixed'
           WHEN notice ?| ARRAY['source_endpoint_id','published_revision_identity','notify_user_ids'] THEN 'legacy'
           WHEN notice ? 'instance_ids' THEN 'instance_candidate'
           ELSE 'unknown'
         END AS format
  FROM candidates
)
SELECT event, format, status, locked, wakeup_pending, projected, count(*) AS total
FROM classified
GROUP BY event, format, status, locked, wakeup_pending, projected
ORDER BY event, format, status, locked, wakeup_pending, projected;

-- 评论 worker 也处理其他事件。孤立、错配和非提及任务分开计数。
SELECT job.worker, job.state,
       CASE WHEN event.id IS NULL THEN 'unmatched'
            WHEN job.worker <> event.worker THEN 'worker_mismatch'
            WHEN event.event IN ('mention.notify','comment.post_created') THEN event.event
            ELSE 'other' END AS route,
       event.status, count(*) AS total
FROM public.oban_jobs AS job
LEFT JOIN cms.outbox_events AS event ON event.id::text = job.args->>'event_id'
WHERE event.event IN ('mention.notify','comment.post_created')
   OR job.worker IN ('GroupherServer.Jobs.CMSMentionNotifier','GroupherServer.Jobs.CMSOutboxComment')
GROUP BY job.worker, job.state, route, event.status
ORDER BY job.worker, job.state, route, event.status;
-- 当前选版和逻辑实例只核对证据。共享关系的空绑定合法，未知授权另查。
SELECT CASE WHEN edge.source_comment_id IS NULL THEN 'article' ELSE 'comment' END AS source,
       CASE WHEN edge.source_comment_id IS NULL THEN head.snapshot_id IS DISTINCT FROM edge.snapshot_id
            ELSE body.version IS DISTINCT FROM edge.comment_version
              OR body.body_hash IS DISTINCT FROM edge.comment_body_hash END AS selection_mismatch,
       edge.source_binding_ref IS NOT NULL AND source_scope.id IS NULL AS source_scope_unconfirmed,
       edge.target_binding_ref IS NOT NULL AND target_scope.id IS NULL AS target_scope_unconfirmed,
       count(*) AS total
FROM cms.mention_relations AS edge
LEFT JOIN cms.article_publics AS head ON head.article_id = edge.source_article_id
LEFT JOIN cms.comment_bodies AS body ON body.comment_id = edge.source_comment_id
LEFT JOIN cms.binding_instances AS source_scope
  ON source_scope.id = edge.source_binding_ref AND source_scope.closed_at IS NULL
  AND source_scope.article_id = coalesce(edge.source_article_id, edge.source_parent_id)
LEFT JOIN cms.binding_instances AS target_scope
  ON target_scope.id = edge.target_binding_ref AND target_scope.closed_at IS NULL
  AND target_scope.article_id = coalesce(edge.target_article_id, edge.target_parent_id)
GROUP BY 1, 2, 3, 4 ORDER BY 1, 2, 3, 4;

-- 终局凭据允许独立于当前边存续。缺边须对账，不能据此重发。
SELECT receipt.source_type, receipt.scope_type, receipt.occurrence_type,
       receipt.revoked_at IS NOT NULL AS revoked, receipt.withdrawn_at IS NOT NULL AS withdrawn,
       edge.id IS NOT NULL AS edge_present, count(*) AS total
FROM cms.mention_receipts AS receipt
LEFT JOIN cms.mention_relations AS edge ON edge.id = receipt.instance_id
GROUP BY 1, 2, 3, 4, 5, 6 ORDER BY 1, 2, 3, 4, 5, 6;

-- 只统计已知评论来源，未装配的意图必须由责任方核实。
SELECT event.type, event.dispatch_status, work.listener_key, work.status, count(*) AS total
FROM public.event_hub_events AS event
LEFT JOIN public.event_hub_work_items AS work ON work.event_id = event.id
WHERE event.type IN ('post_comment_started','post_comment_opened','post_comment_noticed',
                     'post_comment_notice_rechecked','post_comment_review_page')
GROUP BY 1, 2, 3, 4 ORDER BY 1, 2, 3, 4;
ROLLBACK;
