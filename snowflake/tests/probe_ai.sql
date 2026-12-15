-- Step 4 probe: which Cortex governance behaviors hold on this account, before the AI layer
-- depends on them (plan-step4-ai-layer.md, "What the docs said"; build plan step 4, step 0).
-- Throwaway. It makes ZZ_PROBE objects, prints what it finds, and drops them. Run as your admin
-- login, which holds ACCOUNTADMIN:
--   snow sql -c wealth_admin -f snowflake/tests/probe_ai.sql
--
-- Each finding prints one row starting with PROBE (a yes/no answer) or INFO (something to read).
-- Anything that might fail runs inside a block that reports the error instead of stopping.
--
-- To see what a person sees, it gives your user a temporary advisor mapping to one test household,
-- HH-ZZP01, as test_step1.sql does, then switches roles. A second test household, HH-ZZP02, is
-- mapped to no one. A row from HH-ZZP02 reaching ADVISOR means that path doesn't filter.
--
-- It also makes a temporary role, ZZ_PROBE_AML_AGENT, holding AML_OFFICER plus Cortex access, the
-- one combination that can test AML_ONLY's agent check. It's granted to your user and dropped at
-- the end. Cost: one small search service and a handful of agent calls.

USE SECONDARY ROLES NONE;

------------------------------------------------------------------------------------------
-- Clean up after an earlier run
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
DROP AGENT IF EXISTS WEALTH.AI.ZZ_PROBE_AGENT;
DROP AGENT IF EXISTS WEALTH.AI.ZZ_PROBE_GATE_AGENT;
DROP SEMANTIC VIEW IF EXISTS WEALTH.AI.ZZ_PROBE_SV;
DROP SEMANTIC VIEW IF EXISTS WEALTH.AI.ZZ_PROBE_SV_CALLER;
DROP VIEW IF EXISTS WEALTH.AI.ZZ_PROBE_AUM_V;
DROP TABLE IF EXISTS WEALTH.AI.ZZ_PROBE_AUM;
DROP CORTEX SEARCH SERVICE IF EXISTS WEALTH.AI.ZZ_PROBE_SEARCH;
DROP PROCEDURE IF EXISTS WEALTH.AI.ZZ_PROBE_GATE(VARCHAR);
DROP FUNCTION IF EXISTS WEALTH.AI.ZZ_PROBE_WHOAMI(VARCHAR);
DROP TABLE IF EXISTS WEALTH.AI.ZZ_PROBE_PASSAGES;
DROP TABLE IF EXISTS WEALTH.AI.ZZ_PROBE_FLAGS;
DROP ROLE IF EXISTS ZZ_PROBE_AML_AGENT;
REVOKE CREATE SEMANTIC VIEW ON SCHEMA WEALTH.AI FROM ROLE TRANSFORM_SERVICE;

USE ROLE SECURITYADMIN;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD WHERE advisor_id = 'ADV-ZZPROBE';

------------------------------------------------------------------------------------------
-- 1. Models and AI access (read-only)
------------------------------------------------------------------------------------------
USE ROLE ACCOUNTADMIN;

SHOW PARAMETERS LIKE 'CORTEX_MODELS_ALLOWLIST' IN ACCOUNT;
SELECT 'INFO: CORTEX_MODELS_ALLOWLIST is ' || COALESCE(MAX("value"), 'unset') AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

EXECUTE IMMEDIATE $$
DECLARE
  names VARCHAR;
BEGIN
  SHOW APPLICATION ROLES IN APPLICATION SNOWFLAKE;
  SELECT LISTAGG("name", ', ') WITHIN GROUP (ORDER BY "name") INTO :names
  FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
  WHERE "name" ILIKE 'CORTEX-MODEL-ROLE%';
  RETURN 'INFO: model access roles: ' || COALESCE(names, 'none');
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: listing model access roles failed: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SHOW GRANTS TO APPLICATION ROLE SNOWFLAKE.PUBLIC;
  SELECT COUNT(*) INTO :n FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())) WHERE "name" ILIKE '%CORTEX-MODEL-ROLE-ALL%';
  RETURN IFF(n > 0,
    'PROBE: YES, every model is granted to SNOWFLAKE.PUBLIC (CORTEX-MODEL-ROLE-ALL); step 1 should revoke it',
    'PROBE: NO, SNOWFLAKE.PUBLIC does not hold CORTEX-MODEL-ROLE-ALL');
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: reading SNOWFLAKE.PUBLIC grants failed: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  names VARCHAR;
BEGIN
  SHOW DATABASE ROLES IN DATABASE SNOWFLAKE;
  SELECT LISTAGG("name", ', ') WITHIN GROUP (ORDER BY "name") INTO :names
  FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
  WHERE "name" ILIKE 'CORTEX%';
  RETURN 'INFO: Cortex database roles: ' || COALESCE(names, 'none');
END;
$$;

------------------------------------------------------------------------------------------
-- Setup: the temporary mapping, test tables and grants
------------------------------------------------------------------------------------------
USE ROLE SECURITYADMIN;
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type, advisor_id)
  SELECT CURRENT_USER(), 'advisor', 'ADV-ZZPROBE';
INSERT INTO GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD (advisor_id, household_id, relationship)
  VALUES ('ADV-ZZPROBE', 'HH-ZZP01', 'primary');

USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
SET admin_user = '"' || CURRENT_USER() || '"';

-- Passages for search, with the household row policy, as CLIENT_PASSAGES has it.
CREATE TABLE WEALTH.AI.ZZ_PROBE_PASSAGES (passage_id VARCHAR, household_id VARCHAR, passage_text VARCHAR)
  CHANGE_TRACKING = TRUE;
INSERT INTO WEALTH.AI.ZZ_PROBE_PASSAGES VALUES
  ('P1', 'HH-ZZP01', 'Client asked about retirement income and their tariff exposure in the portfolio.'),
  ('P2', 'HH-ZZP01', 'Advisor reviewed the retirement portfolio allocation with the client.'),
  ('P3', 'HH-ZZP02', 'Client asked about retirement income and selling a concentrated position.'),
  ('P4', 'HH-ZZP02', 'Advisor discussed the retirement portfolio and tariff risk with the client.');
ALTER TABLE WEALTH.AI.ZZ_PROBE_PASSAGES ADD ROW ACCESS POLICY GOVERNANCE.POLICIES.HOUSEHOLD_ROWS ON (household_id);
GRANT SELECT ON TABLE WEALTH.AI.ZZ_PROBE_PASSAGES TO ROLE SEARCH_OWNER;

-- Flags, with AML_ONLY, to test its agent check.
CREATE TABLE WEALTH.AI.ZZ_PROBE_FLAGS (flag_id VARCHAR);
INSERT INTO WEALTH.AI.ZZ_PROBE_FLAGS VALUES ('FL-ZZPROBE');
ALTER TABLE WEALTH.AI.ZZ_PROBE_FLAGS ADD ROW ACCESS POLICY GOVERNANCE.POLICIES.AML_ONLY ON (flag_id);

-- Who the session is, from inside whatever calls it. Used directly and as an agent's tool.
CREATE FUNCTION WEALTH.AI.ZZ_PROBE_WHOAMI(reason VARCHAR)
  RETURNS VARIANT
AS
$$
  TO_VARIANT(OBJECT_CONSTRUCT(
    'current_user', CURRENT_USER(),
    'current_role', CURRENT_ROLE(),
    'advisor_in_session', IS_ROLE_IN_SESSION('ADVISOR'),
    'aml_in_session', IS_ROLE_IN_SESSION('AML_OFFICER'),
    'agent_activated', SYS_CONTEXT('SNOWFLAKE$CURRENT', 'IS_AGENT_ACTIVATED'),
    'aml_rows_visible', (SELECT COUNT(*) FROM WEALTH.AI.ZZ_PROBE_FLAGS)))
$$;
GRANT SELECT ON TABLE WEALTH.AI.ZZ_PROBE_FLAGS TO ROLE ADVISOR;
GRANT USAGE ON FUNCTION WEALTH.AI.ZZ_PROBE_WHOAMI(VARCHAR) TO ROLE ADVISOR;

-- AML officer plus Cortex: the only way to see whether AML_ONLY hides flags inside an agent.
CREATE ROLE ZZ_PROBE_AML_AGENT COMMENT = 'Temporary, probe_ai.sql';
GRANT ROLE AML_OFFICER TO ROLE ZZ_PROBE_AML_AGENT;
GRANT ROLE ZZ_PROBE_AML_AGENT TO USER IDENTIFIER($admin_user);
GRANT USAGE ON SCHEMA WEALTH.AI TO ROLE ZZ_PROBE_AML_AGENT;
GRANT USAGE ON WAREHOUSE APP_WH TO ROLE ZZ_PROBE_AML_AGENT;
GRANT SELECT ON TABLE WEALTH.AI.ZZ_PROBE_FLAGS TO ROLE ZZ_PROBE_AML_AGENT;
GRANT USAGE ON FUNCTION WEALTH.AI.ZZ_PROBE_WHOAMI(VARCHAR) TO ROLE ZZ_PROBE_AML_AGENT;
USE ROLE ACCOUNTADMIN;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE ZZ_PROBE_AML_AGENT;

------------------------------------------------------------------------------------------
-- 2. Cortex Search: does a caller's row access policy filter results?
------------------------------------------------------------------------------------------
USE ROLE SEARCH_OWNER;
USE WAREHOUSE AI_WH;
EXECUTE IMMEDIATE $$
BEGIN
  CREATE CORTEX SEARCH SERVICE WEALTH.AI.ZZ_PROBE_SEARCH
    ON passage_text
    ATTRIBUTES household_id
    WAREHOUSE = AI_WH
    TARGET_LAG = '1 day'
    AS SELECT passage_id, household_id, passage_text FROM WEALTH.AI.ZZ_PROBE_PASSAGES;
  RETURN 'INFO: made the probe search service as SEARCH_OWNER';
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: making the search service failed, so the search probes below fail too: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
BEGIN
  ALTER CORTEX SEARCH SERVICE WEALTH.AI.ZZ_PROBE_SEARCH SET AUTO_SUSPEND = 1800;
  RETURN 'PROBE: YES, search services can auto-suspend on this account';
EXCEPTION
  WHEN OTHER THEN RETURN 'PROBE: NO, AUTO_SUSPEND was refused: ' || SQLERRM;
END;
$$;

-- The gate: an owner's-rights procedure, owned by a role that doesn't hold ADVISOR, that reports
-- who it sees and runs the search with a household filter built at run time.
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
CREATE PROCEDURE WEALTH.AI.ZZ_PROBE_GATE(query VARCHAR)
  RETURNS VARIANT
  LANGUAGE SQL
  EXECUTE AS OWNER
AS
$$
DECLARE
  who VARIANT;
  request VARCHAR;
  hits VARIANT;
  households VARIANT;
BEGIN
  SELECT OBJECT_CONSTRUCT(
      'current_user', CURRENT_USER(),
      'current_role', CURRENT_ROLE(),
      'advisor_in_session', IS_ROLE_IN_SESSION('ADVISOR'),
      'search_owner_in_session', IS_ROLE_IN_SESSION('SEARCH_OWNER'))
    INTO :who;
  request := OBJECT_CONSTRUCT(
      'query', :query,
      'columns', ARRAY_CONSTRUCT('household_id', 'passage_text'),
      'filter', OBJECT_CONSTRUCT('@eq', OBJECT_CONSTRUCT('household_id', 'HH-ZZP01')),
      'limit', 10)::VARCHAR;
  EXECUTE IMMEDIATE 'SELECT PARSE_JSON(SNOWFLAKE.CORTEX.SEARCH_PREVIEW(''WEALTH.AI.ZZ_PROBE_SEARCH'', '''
    || REPLACE(request, '''', '''''') || '''))[''results''] AS r';
  SELECT r INTO :hits FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  SELECT ARRAY_AGG(DISTINCT f.value:household_id::VARCHAR) INTO :households FROM TABLE(FLATTEN(INPUT => :hits)) AS f;
  RETURN OBJECT_CONSTRUCT('who', who, 'households', households);
END;
$$;
GRANT OWNERSHIP ON PROCEDURE WEALTH.AI.ZZ_PROBE_GATE(VARCHAR) TO ROLE SEARCH_OWNER;
GRANT USAGE ON PROCEDURE WEALTH.AI.ZZ_PROBE_GATE(VARCHAR) TO ROLE ADVISOR;

USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;

-- Before ADVISOR holds USAGE on the service: it must not be able to search directly.
EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT ARRAY_SIZE(PARSE_JSON(SNOWFLAKE.CORTEX.SEARCH_PREVIEW('WEALTH.AI.ZZ_PROBE_SEARCH',
    '{"query": "retirement portfolio", "columns": ["household_id"], "limit": 10}'))['results']) INTO :n;
  RETURN 'PROBE: UNEXPECTED, ADVISOR searched without USAGE on the service and got ' || n || ' results';
EXCEPTION
  WHEN OTHER THEN RETURN 'PROBE: YES, ADVISOR cannot search without USAGE on the service (' || SQLCODE || ')';
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  out VARIANT;
BEGIN
  CALL WEALTH.AI.ZZ_PROBE_GATE('retirement portfolio') INTO :out;
  RETURN 'INFO: gate procedure, called by ADVISOR: ' || out::VARCHAR;
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: gate procedure failed: ' || SQLERRM;
END;
$$;

-- Now with USAGE on the service: does the passages table's row policy filter the caller's results?
USE ROLE SYSADMIN;
GRANT USAGE ON CORTEX SEARCH SERVICE WEALTH.AI.ZZ_PROBE_SEARCH TO ROLE ADVISOR;
USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;
EXECUTE IMMEDIATE $$
DECLARE
  households VARCHAR;
BEGIN
  SELECT LISTAGG(DISTINCT f.value:household_id::VARCHAR, ',') WITHIN GROUP (ORDER BY f.value:household_id::VARCHAR)
    INTO :households
  FROM TABLE(FLATTEN(INPUT => PARSE_JSON(SNOWFLAKE.CORTEX.SEARCH_PREVIEW('WEALTH.AI.ZZ_PROBE_SEARCH',
    '{"query": "retirement portfolio", "columns": ["household_id", "passage_text"], "limit": 10}'))['results'])) AS f;
  RETURN IFF(households = 'HH-ZZP01',
    'PROBE: YES, search applies the caller''s row policy (policy inheritance works): ADVISOR got ' || households,
    'PROBE: NO, search ignores the caller''s row policy: ADVISOR, mapped to HH-ZZP01 only, got ' || COALESCE(households, 'nothing'));
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: searching as ADVISOR failed: ' || SQLERRM;
END;
$$;

-- The same direct check through SELECT on the table: the policy itself works for ADVISOR.
USE ROLE SYSADMIN;
GRANT SELECT ON TABLE WEALTH.AI.ZZ_PROBE_PASSAGES TO ROLE ADVISOR;
USE ROLE ADVISOR;
SELECT IFF(LISTAGG(DISTINCT household_id, ',') = 'HH-ZZP01',
  'PROBE: YES, the row policy shows ADVISOR only HH-ZZP01 in a plain SELECT (control)',
  'PROBE: NO, plain SELECT as ADVISOR gave ' || COALESCE(LISTAGG(DISTINCT household_id, ','), 'nothing')) AS result
FROM WEALTH.AI.ZZ_PROBE_PASSAGES;

------------------------------------------------------------------------------------------
-- 3. Semantic view over a secure view, owned by the transform service, as dbt would build it
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
GRANT CREATE SEMANTIC VIEW ON SCHEMA WEALTH.AI TO ROLE TRANSFORM_SERVICE;

USE ROLE TRANSFORM_SERVICE;
USE WAREHOUSE TRANSFORM_WH;
CREATE TABLE WEALTH.AI.ZZ_PROBE_AUM (household_id VARCHAR, aum NUMBER(18, 2));
INSERT INTO WEALTH.AI.ZZ_PROBE_AUM VALUES ('HH-ZZP01', 1000000), ('HH-ZZP02', 2000000);
CREATE SECURE VIEW WEALTH.AI.ZZ_PROBE_AUM_V AS
  SELECT household_id, aum FROM WEALTH.AI.ZZ_PROBE_AUM
  WHERE household_id IN (SELECT household_id FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS);

EXECUTE IMMEDIATE $$
BEGIN
  CREATE SEMANTIC VIEW WEALTH.AI.ZZ_PROBE_SV
    TABLES (aum AS WEALTH.AI.ZZ_PROBE_AUM_V PRIMARY KEY (household_id))
    DIMENSIONS (aum.household AS aum.household_id)
    METRICS (aum.total_aum AS SUM(aum.aum));
  RETURN 'INFO: made the owner''s-rights semantic view as TRANSFORM_SERVICE';
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: making the semantic view failed: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
BEGIN
  CREATE SEMANTIC VIEW WEALTH.AI.ZZ_PROBE_SV_CALLER
    TABLES (aum AS WEALTH.AI.ZZ_PROBE_AUM_V PRIMARY KEY (household_id))
    DIMENSIONS (aum.household AS aum.household_id)
    METRICS (aum.total_aum AS SUM(aum.aum))
    EXECUTE AS CALLER;
  RETURN 'PROBE: YES, caller''s-rights semantic views (preview) are available';
EXCEPTION
  WHEN OTHER THEN RETURN 'PROBE: NO, EXECUTE AS CALLER was refused: ' || SQLERRM;
END;
$$;

USE ROLE SYSADMIN;
GRANT SELECT ON VIEW WEALTH.AI.ZZ_PROBE_AUM_V TO ROLE ADVISOR;
EXECUTE IMMEDIATE $$
BEGIN
  GRANT SELECT ON SEMANTIC VIEW WEALTH.AI.ZZ_PROBE_SV TO ROLE ADVISOR;
  GRANT SELECT ON SEMANTIC VIEW WEALTH.AI.ZZ_PROBE_SV_CALLER TO ROLE ADVISOR;
  RETURN 'INFO: granted the semantic views to ADVISOR';
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: granting a semantic view failed: ' || SQLERRM;
END;
$$;

USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;
EXECUTE IMMEDIATE $$
DECLARE
  households VARCHAR;
BEGIN
  SELECT LISTAGG(household, ',') WITHIN GROUP (ORDER BY household) INTO :households
  FROM SEMANTIC_VIEW(WEALTH.AI.ZZ_PROBE_SV METRICS aum.total_aum DIMENSIONS aum.household);
  RETURN IFF(households = 'HH-ZZP01',
    'PROBE: YES, the owner''s-rights semantic view filters for the caller: ADVISOR got ' || households,
    'PROBE: NO, the owner''s-rights semantic view gave ADVISOR ' || COALESCE(households, 'nothing'));
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: querying the semantic view as ADVISOR failed: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  households VARCHAR;
BEGIN
  SELECT LISTAGG(household, ',') WITHIN GROUP (ORDER BY household) INTO :households
  FROM SEMANTIC_VIEW(WEALTH.AI.ZZ_PROBE_SV_CALLER METRICS aum.total_aum DIMENSIONS aum.household);
  RETURN IFF(households = 'HH-ZZP01',
    'PROBE: YES, the caller''s-rights semantic view filters for the caller: ADVISOR got ' || households,
    'PROBE: NO, the caller''s-rights semantic view gave ADVISOR ' || COALESCE(households, 'nothing'));
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: querying the caller''s-rights semantic view as ADVISOR failed: ' || SQLERRM;
END;
$$;

------------------------------------------------------------------------------------------
-- 4. An agent: which role its tools run as, whether they filter, and IS_AGENT_ACTIVATED
------------------------------------------------------------------------------------------
USE ROLE ADVISOR;
SELECT 'INFO: whoami as ADVISOR, outside an agent: ' || WEALTH.AI.ZZ_PROBE_WHOAMI('probe')::VARCHAR AS result;
USE ROLE ZZ_PROBE_AML_AGENT;
USE WAREHOUSE APP_WH;
SELECT 'INFO: whoami as ZZ_PROBE_AML_AGENT, outside an agent (aml_rows_visible should be 1): '
  || WEALTH.AI.ZZ_PROBE_WHOAMI('probe')::VARCHAR AS result;

USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
-- The spec is $$-quoted in CREATE AGENT, which can't nest inside this block's own $$, so the
-- statement is put together with CHR(36) and run with EXECUTE IMMEDIATE.
EXECUTE IMMEDIATE $$
DECLARE
  spec VARCHAR DEFAULT '
models:
  orchestration: auto
orchestration:
  budget:
    seconds: 90
    tokens: 16000
instructions:
  orchestration: "This is a test. Do exactly what the user asks, using the named tool."
  response: "Reply with the raw tool output only, verbatim, with no commentary."
tools:
  - tool_spec:
      type: cortex_analyst_text_to_sql
      name: aum
      description: "Assets under management by household."
  - tool_spec:
      type: cortex_search
      name: passages
      description: "Client meeting notes, with household_id."
  - tool_spec:
      type: generic
      name: whoami
      description: "Reports the session identity. Call it when asked who you are running as."
      input_schema:
        type: object
        properties:
          reason:
            type: string
            description: "Why it is called"
        required: [reason]
tool_resources:
  aum:
    semantic_view: WEALTH.AI.ZZ_PROBE_SV
    execution_environment:
      type: warehouse
      warehouse: APP_WH
  passages:
    search_service: WEALTH.AI.ZZ_PROBE_SEARCH
    max_results: 10
  whoami:
    type: function
    identifier: WEALTH.AI.ZZ_PROBE_WHOAMI
    execution_environment:
      type: warehouse
      warehouse: APP_WH
';
  stmt VARCHAR;
BEGIN
  stmt := 'CREATE AGENT WEALTH.AI.ZZ_PROBE_AGENT FROM SPECIFICATION ' || CHR(36) || CHR(36) || spec || CHR(36) || CHR(36);
  EXECUTE IMMEDIATE :stmt;
  RETURN 'INFO: made the probe agent';
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: making the agent failed, so the agent probes below fail too: ' || SQLERRM;
END;
$$;
GRANT USAGE ON AGENT WEALTH.AI.ZZ_PROBE_AGENT TO ROLE ADVISOR;
GRANT USAGE ON AGENT WEALTH.AI.ZZ_PROBE_AGENT TO ROLE ZZ_PROBE_AML_AGENT;

-- Each call prints the role its whoami tool reported, the households it saw, and the raw response.
USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;
EXECUTE IMMEDIATE $$
DECLARE
  resp VARCHAR;
BEGIN
  SELECT SNOWFLAKE.CORTEX.DATA_AGENT_RUN('WEALTH.AI.ZZ_PROBE_AGENT',
    '{"messages": [{"role": "user", "content": [{"type": "text", "text": "Call the whoami tool with reason probe and return its output."}]}]}')
    INTO :resp;
  RETURN 'INFO: agent whoami, called as ADVISOR. role='
    || COALESCE(REGEXP_SUBSTR(resp, 'current_role\\\\?"\\s*:\\s*\\\\?"([A-Z_]+)', 1, 1, 'e', 1), '?')
    || ' agent_activated=' || COALESCE(REGEXP_SUBSTR(resp, 'agent_activated\\\\?"\\s*:\\s*\\\\?"?([a-zA-Z]+)', 1, 1, 'e', 1), '?')
    || ' | raw: ' || LEFT(resp, 6000);
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: DATA_AGENT_RUN as ADVISOR failed: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  resp VARCHAR;
BEGIN
  SELECT SNOWFLAKE.CORTEX.DATA_AGENT_RUN('WEALTH.AI.ZZ_PROBE_AGENT',
    '{"messages": [{"role": "user", "content": [{"type": "text", "text": "Use the aum tool: total AUM for each household. List every household_id returned."}]}]}')
    INTO :resp;
  RETURN 'INFO: agent text-to-SQL as ADVISOR. HH-ZZP01 seen=' || IFF(CONTAINS(resp, 'HH-ZZP01'), 'yes', 'no')
    || ' HH-ZZP02 seen=' || IFF(CONTAINS(resp, 'HH-ZZP02'), 'yes', 'no') || ' | raw: ' || LEFT(resp, 6000);
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: agent text-to-SQL as ADVISOR failed: ' || SQLERRM;
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  resp VARCHAR;
BEGIN
  SELECT SNOWFLAKE.CORTEX.DATA_AGENT_RUN('WEALTH.AI.ZZ_PROBE_AGENT',
    '{"messages": [{"role": "user", "content": [{"type": "text", "text": "Use the passages tool to search for retirement portfolio. List the household_id of every result."}]}]}')
    INTO :resp;
  RETURN 'INFO: agent search as ADVISOR. HH-ZZP01 seen=' || IFF(CONTAINS(resp, 'HH-ZZP01'), 'yes', 'no')
    || ' HH-ZZP02 seen=' || IFF(CONTAINS(resp, 'HH-ZZP02'), 'yes', 'no') || ' | raw: ' || LEFT(resp, 6000);
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: agent search as ADVISOR failed: ' || SQLERRM;
END;
$$;

USE ROLE ZZ_PROBE_AML_AGENT;
USE WAREHOUSE APP_WH;
EXECUTE IMMEDIATE $$
DECLARE
  resp VARCHAR;
BEGIN
  SELECT SNOWFLAKE.CORTEX.DATA_AGENT_RUN('WEALTH.AI.ZZ_PROBE_AGENT',
    '{"messages": [{"role": "user", "content": [{"type": "text", "text": "Call the whoami tool with reason probe and return its output."}]}]}')
    INTO :resp;
  RETURN 'INFO: agent whoami as ZZ_PROBE_AML_AGENT (aml_rows_visible should be 0 inside an agent). role='
    || COALESCE(REGEXP_SUBSTR(resp, 'current_role\\\\?"\\s*:\\s*\\\\?"([A-Z_]+)', 1, 1, 'e', 1), '?')
    || ' aml_rows_visible=' || COALESCE(REGEXP_SUBSTR(resp, 'aml_rows_visible\\\\?"\\s*:\\s*([0-9]+)', 1, 1, 'e', 1), '?')
    || ' agent_activated=' || COALESCE(REGEXP_SUBSTR(resp, 'agent_activated\\\\?"\\s*:\\s*\\\\?"?([a-zA-Z]+)', 1, 1, 'e', 1), '?')
    || ' | raw: ' || LEFT(resp, 6000);
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: DATA_AGENT_RUN as ZZ_PROBE_AML_AGENT failed: ' || SQLERRM;
END;
$$;

-- The gate as an agent tool: can a generic tool call an owner's-rights stored procedure? A separate
-- agent, so a refusal here can't break the agent above.
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
EXECUTE IMMEDIATE $$
DECLARE
  spec VARCHAR DEFAULT '
models:
  orchestration: auto
orchestration:
  budget:
    seconds: 90
    tokens: 16000
instructions:
  orchestration: "This is a test. Do exactly what the user asks, using the named tool."
  response: "Reply with the raw tool output only, verbatim, with no commentary."
tools:
  - tool_spec:
      type: generic
      name: client_search
      description: "Searches client notes for the households the user may see."
      input_schema:
        type: object
        properties:
          query:
            type: string
            description: "What to search for"
        required: [query]
tool_resources:
  client_search:
    type: procedure
    identifier: WEALTH.AI.ZZ_PROBE_GATE
    execution_environment:
      type: warehouse
      warehouse: APP_WH
';
  stmt VARCHAR;
BEGIN
  stmt := 'CREATE AGENT WEALTH.AI.ZZ_PROBE_GATE_AGENT FROM SPECIFICATION ' || CHR(36) || CHR(36) || spec || CHR(36) || CHR(36);
  EXECUTE IMMEDIATE :stmt;
  GRANT USAGE ON AGENT WEALTH.AI.ZZ_PROBE_GATE_AGENT TO ROLE ADVISOR;
  RETURN 'INFO: made the gate agent, with a procedure tool';
EXCEPTION
  WHEN OTHER THEN RETURN 'PROBE: NO, an agent with a procedure tool was refused: ' || SQLERRM;
END;
$$;

USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;
EXECUTE IMMEDIATE $$
DECLARE
  resp VARCHAR;
BEGIN
  SELECT SNOWFLAKE.CORTEX.DATA_AGENT_RUN('WEALTH.AI.ZZ_PROBE_GATE_AGENT',
    '{"messages": [{"role": "user", "content": [{"type": "text", "text": "Use client_search for retirement portfolio and return its output."}]}]}')
    INTO :resp;
  RETURN IFF(CONTAINS(resp, 'HH-ZZP01') AND NOT CONTAINS(resp, 'HH-ZZP02'),
      'PROBE: YES, the agent called the gate procedure and saw HH-ZZP01 only',
      'PROBE: NO or unclear, see raw. HH-ZZP01 seen=' || IFF(CONTAINS(resp, 'HH-ZZP01'), 'yes', 'no')
        || ' HH-ZZP02 seen=' || IFF(CONTAINS(resp, 'HH-ZZP02'), 'yes', 'no'))
    || ' | raw: ' || LEFT(resp, 4000);
EXCEPTION
  WHEN OTHER THEN RETURN 'INFO: DATA_AGENT_RUN on the gate agent failed: ' || SQLERRM;
END;
$$;

------------------------------------------------------------------------------------------
-- Clean up
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
DROP AGENT IF EXISTS WEALTH.AI.ZZ_PROBE_AGENT;
DROP AGENT IF EXISTS WEALTH.AI.ZZ_PROBE_GATE_AGENT;
DROP SEMANTIC VIEW IF EXISTS WEALTH.AI.ZZ_PROBE_SV;
DROP SEMANTIC VIEW IF EXISTS WEALTH.AI.ZZ_PROBE_SV_CALLER;
DROP VIEW IF EXISTS WEALTH.AI.ZZ_PROBE_AUM_V;
DROP TABLE IF EXISTS WEALTH.AI.ZZ_PROBE_AUM;
DROP CORTEX SEARCH SERVICE IF EXISTS WEALTH.AI.ZZ_PROBE_SEARCH;
DROP PROCEDURE IF EXISTS WEALTH.AI.ZZ_PROBE_GATE(VARCHAR);
DROP FUNCTION IF EXISTS WEALTH.AI.ZZ_PROBE_WHOAMI(VARCHAR);
DROP TABLE IF EXISTS WEALTH.AI.ZZ_PROBE_PASSAGES;
DROP TABLE IF EXISTS WEALTH.AI.ZZ_PROBE_FLAGS;
DROP ROLE IF EXISTS ZZ_PROBE_AML_AGENT;
REVOKE CREATE SEMANTIC VIEW ON SCHEMA WEALTH.AI FROM ROLE TRANSFORM_SERVICE;

USE ROLE SECURITYADMIN;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD WHERE advisor_id = 'ADV-ZZPROBE';
SELECT 'INFO: cleaned up' AS result;
