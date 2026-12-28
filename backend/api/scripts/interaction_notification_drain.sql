-- psql -X -h 127.0.0.1 -p 5432 -d <owned-test-db> -v expected_db=<owned-test-db> -f scripts/interaction_notification_drain.sql
-- 先按独立归属清单确认精确库名，再执行。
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

-- Job 仅负责唤醒。逐事件领取和原证才是持久边界。
SELECT worker, queue, state, count(*) AS jobs
FROM public.oban_jobs
WHERE (worker IN ('GroupherServer.Jobs.InteractionDispatch', 'Elixir.GroupherServer.Jobs.InteractionDispatch')
       OR (worker IN ('GroupherServer.Jobs.InteractionConsume', 'Elixir.GroupherServer.Jobs.InteractionConsume')
           AND args->>'role' = 'notification'))
  AND state::text IN ('available', 'scheduled', 'executing', 'retryable', 'suspended')
GROUP BY worker, queue, state
ORDER BY worker, queue, state;

WITH inventory AS (
  SELECT e.wakeup_pending, t.status, t.lease_until, t.available_at,
         CASE
           WHEN e.type NOT IN ('upvote', 'collect') THEN 'unsupported'
           WHEN e.identity_erased_at IS NOT NULL OR e.identity_ref IS NULL
             OR e.author_user_ref IS NULL OR e.identity_ref = e.author_user_ref THEN 'no_recipient'
           WHEN o.fact_ref IS NOT NULL THEN 'original'
           ELSE 'missing_or_mismatched_original'
         END AS proof
  FROM cms.interaction_events e
  LEFT JOIN cms.interaction_todos t ON t.event_id = e.id AND t.consumer = 'notification'
  LEFT JOIN cms.interaction_notice_origins o
    ON o.fact_ref = e.fact_ref
   AND o.actor_id = e.identity_ref AND o.recipient_id = e.author_user_ref
   AND o.type = e.type AND o.target_type = e.target_type
   AND o.stable_target_ref = e.stable_target_ref AND o.article_ref = e.article_ref
   AND o.thread = e.article_thread
   AND ((e.action = 'add' AND o.event_id = e.id AND o.operation_ref = e.operation_ref
         AND o.occurred_at = e.occurred_at AND o.community_id IS NOT DISTINCT FROM e.community_ref
         AND o.binding_ref IS NOT DISTINCT FROM e.binding_ref)
        OR (e.action = 'remove' AND o.remove_event_id = e.id AND o.removed_at = e.occurred_at))
  WHERE t.id IS NOT NULL OR (e.wakeup_pending AND e.type IN ('upvote', 'collect'))
)
SELECT proof, CASE
         WHEN status IS NULL AND wakeup_pending THEN 'undispatched'
         WHEN status = 'claimed' AND lease_until <= transaction_timestamp() THEN 'expired'
         WHEN status = 'claimed' THEN 'leased'
         WHEN status = 'pending' AND available_at > transaction_timestamp() THEN 'backoff'
         ELSE status::text
       END AS phase,
       count(*) AS events
FROM inventory
GROUP BY 1, 2
ORDER BY 1, 2;

SELECT count(*) FILTER (WHERE withdrawn_at IS NULL) AS active,
       count(*) FILTER (WHERE withdrawn_at IS NOT NULL) AS withdrawn
FROM messaging.notice_facts
WHERE occurrence_type = 'interaction';

-- 旧行只作历史证据，核对停流前后差异，禁止用来回填。
SELECT type, count(*) AS legacy_rows, max(inserted_at) AS latest_legacy_insert,
       max(updated_at) AS latest_legacy_update
FROM messaging.notices
WHERE type IN ('upvote', 'collect')
GROUP BY type ORDER BY type;
ROLLBACK;
