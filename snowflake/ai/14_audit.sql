-- Step 4, step 9: the agent audit view (docs/build-plan-step4.md; design plan, Audit).
--
-- GOVERNANCE.AUDIT.AGENT_ACTIVITY has one row per agent request: who asked, under which role,
-- which agent, when, through which interface (SQL's DATA_AGENT_RUN or CoWork), the models and
-- what they cost, every tool query the request ran, and every object those queries read.
--
-- Where it comes from, as checked on the account on 2026-12-11:
--   - SNOWFLAKE.ACCOUNT_USAGE.CORTEX_AGENT_USAGE_HISTORY: one row per request. The role is in
--     METADATA:role_name, the models are the keys of TOKENS_GRANULAR's cortex_agents object.
--     It's granted to the SNOWFLAKE.USAGE_VIEWER database role, not GOVERNANCE_VIEWER.
--   - QUERY_HISTORY: each tool call the agent makes runs as the asking user and role, with
--     QUERY_TAG = 'cortex-agent-<request_id>'. A gate call shows as CALL ...SEARCH_CLIENT_DOCUMENTS
--     under the asking role; its owner's-rights statements run as SEARCH_GATE, untagged.
--   - ACCESS_HISTORY: the objects each query read. ROOT_QUERY_ID ties the gate's own statements
--     to the tagged CALL, so what the gate read shows under the request too.
-- Account usage lags, usually by under an hour and at most by about three hours.
--
-- Converges: the grant is idempotent, and the view is CREATE OR REPLACE with COPY GRANTS.
-- Owned by SECURITYADMIN, like the other audit views; only compliance reads it.

USE ROLE ACCOUNTADMIN;
-- SECURITYADMIN reads query and access history through GOVERNANCE_VIEWER (01_account.sql); agent
-- usage needs USAGE_VIEWER too.
GRANT DATABASE ROLE SNOWFLAKE.USAGE_VIEWER TO ROLE SECURITYADMIN;

USE ROLE SECURITYADMIN;

CREATE OR REPLACE SECURE VIEW GOVERNANCE.AUDIT.AGENT_ACTIVITY
  COPY GRANTS
  COMMENT = 'One row per Cortex agent request: user, role, agent, models, credits, tool queries and the objects they read. Lags up to about three hours.'
AS
WITH requests AS (
  SELECT
    u.request_id,
    u.parent_request_id,
    u.thread_id,
    u.start_time,
    u.end_time,
    u.user_name,
    u.metadata:role_name::VARCHAR                                   AS role_name,
    u.agent_database_name || '.' || u.agent_schema_name || '.' || u.agent_name AS agent_name,
    u.metadata:agent_version_name::VARCHAR                          AS agent_version,
    u.metadata:interaction_interface::VARCHAR                       AS interface,
    u.tokens,
    u.token_credits,
    u.tokens_granular
  FROM SNOWFLAKE.ACCOUNT_USAGE.CORTEX_AGENT_USAGE_HISTORY AS u
),
models AS (
  SELECT r.request_id, ARRAY_AGG(DISTINCT m.key) WITHIN GROUP (ORDER BY m.key) AS models
  FROM requests AS r,
    LATERAL FLATTEN(INPUT => r.tokens_granular) AS g,
    LATERAL FLATTEN(INPUT => g.value) AS per_request,
    LATERAL FLATTEN(INPUT => per_request.value:cortex_agents, OUTER => FALSE) AS m
  GROUP BY r.request_id
),
tool_queries AS (
  SELECT
    r.request_id,
    q.query_id,
    q.start_time,
    q.role_name,
    q.query_type,
    q.execution_status,
    q.rows_produced,
    LEFT(q.query_text, 2000) AS query_text
  FROM requests AS r
  JOIN SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY AS q
    ON q.query_tag = 'cortex-agent-' || r.request_id
   AND q.start_time BETWEEN DATEADD(minute, -1, r.start_time) AND DATEADD(minute, 10, r.end_time)
),
objects AS (
  SELECT t.request_id, ARRAY_AGG(DISTINCT o.value:objectName::VARCHAR) AS objects_read
  FROM tool_queries AS t
  JOIN SNOWFLAKE.ACCOUNT_USAGE.ACCESS_HISTORY AS a
    ON (a.query_id = t.query_id OR a.root_query_id = t.query_id)
   AND a.query_start_time BETWEEN DATEADD(minute, -1, t.start_time) AND DATEADD(minute, 10, t.start_time),
    LATERAL FLATTEN(INPUT => a.base_objects_accessed) AS o
  GROUP BY t.request_id
),
tools AS (
  SELECT
    request_id,
    COUNT(*) AS tool_query_count,
    ARRAY_AGG(OBJECT_CONSTRUCT(
      'query_id', query_id,
      'role', role_name,
      'type', query_type,
      'status', execution_status,
      'rows', rows_produced,
      'text', query_text
    )) WITHIN GROUP (ORDER BY start_time) AS tool_queries
  FROM tool_queries
  GROUP BY request_id
)
SELECT
  r.request_id,
  r.parent_request_id,
  r.thread_id,
  r.start_time,
  r.end_time,
  r.user_name,
  r.role_name,
  r.agent_name,
  r.agent_version,
  r.interface,
  m.models,
  r.tokens,
  r.token_credits,
  COALESCE(t.tool_query_count, 0) AS tool_query_count,
  t.tool_queries,
  o.objects_read
FROM requests AS r
LEFT JOIN models  AS m ON m.request_id = r.request_id
LEFT JOIN tools   AS t ON t.request_id = r.request_id
LEFT JOIN objects AS o ON o.request_id = r.request_id;

-- Compliance reads it; USAGE on GOVERNANCE and GOVERNANCE.AUDIT come from 05_governance.sql.
GRANT SELECT ON VIEW GOVERNANCE.AUDIT.AGENT_ACTIVITY TO ROLE COMPLIANCE_OFFICER;
