-- Step 1, script 07: account-level grants and cost guardrails that need the roles and
-- warehouses to exist, and that only ACCOUNTADMIN can make.
-- Run as ACCOUNTADMIN, after 06. Safe to rerun.
-- Variable (snowflake/run_step1.sh passes it): admin_email, a verified email address of a user
-- in this account, for budget alerts.

USE ROLE ACCOUNTADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

------------------------------------------------------------------------------------------
-- AI features only for the roles that call them, and models only for the roles that use them.
-- The AML officer gets none. Changed for step 4 (build plan step 4, step 1), and written to
-- converge on an account that ran the earlier version.
------------------------------------------------------------------------------------------

-- Service roles call AI functions from SQL, so they hold CORTEX_USER.
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE TRANSFORM_SERVICE;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE SEARCH_OWNER;
-- The gate calls SEARCH_PREVIEW on CLIENT_DOCS_SEARCH, which needs CORTEX_USER (CORTEX_EMBED_USER
-- is not enough). Its only model role is the embedding model, so it can complete nothing.
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE SEARCH_GATE;
REVOKE DATABASE ROLE SNOWFLAKE.CORTEX_EMBED_USER FROM ROLE SEARCH_GATE;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE DRAFTING_SERVICE;

-- Business roles use AI only through the agent, so they hold CORTEX_AGENT_USER, which runs
-- agents but not AI functions from SQL. The earlier version granted them CORTEX_USER, so it's
-- revoked here; revoking a grant that isn't there changes nothing.
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_AGENT_USER TO ROLE ADVISOR;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_AGENT_USER TO ROLE BRANCH_MANAGER;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_AGENT_USER TO ROLE COMPLIANCE_OFFICER;
-- The assistant answers data questions with Cortex Analyst, which needs its own database role
-- (CORTEX_USER used to cover it; it no longer does for these roles).
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_ANALYST_USER TO ROLE ADVISOR;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_ANALYST_USER TO ROLE BRANCH_MANAGER;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_ANALYST_USER TO ROLE COMPLIANCE_OFFICER;
REVOKE DATABASE ROLE SNOWFLAKE.CORTEX_USER FROM ROLE ADVISOR;
REVOKE DATABASE ROLE SNOWFLAKE.CORTEX_USER FROM ROLE BRANCH_MANAGER;
REVOKE DATABASE ROLE SNOWFLAKE.CORTEX_USER FROM ROLE COMPLIANCE_OFFICER;

-- Model access. A call is allowed if either the account allowlist or a model role permits it.
-- New accounts allow every model both ways: the allowlist is ALL, and SNOWFLAKE.PUBLIC holds
-- CORTEX-MODEL-ROLE-ALL (step 4 probe, 2026-12-11). So each role first gets the model roles it
-- needs, and only then are the two open doors closed, so no pipeline loses a model it uses.
--   * Transform service: the notes model (NOTES_MODEL, claude-sonnet-4-5) and the models
--     behind AI_EXTRACT and AI_PARSE_DOCUMENT. AI_REDACT has no model role of its own;
--     test_step4.sql calls each function as the transform service to prove it still works.
--   * Search owner: the embedding model Cortex Search uses by default.
--   * Business roles: the agent's two candidate models. Step 4's agent step pins one and this
--     list keeps only that one.
--   * Drafting: none until drafting is built (with streaming).
-- Later step 4 steps add the summary, classification and embedding models they use.
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-CLAUDE-SONNET-4-5"           TO ROLE TRANSFORM_SERVICE;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-ARCTIC-EXTRACT"              TO ROLE TRANSFORM_SERVICE;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-ARCTIC-EXTRACT-ANSWER"       TO ROLE TRANSFORM_SERVICE;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-ARCTIC-PARSE-DOCUMENT"       TO ROLE TRANSFORM_SERVICE;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-SNOWFLAKE-ARCTIC-EMBED-M-V1.5" TO ROLE SEARCH_OWNER;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-SNOWFLAKE-ARCTIC-EMBED-M-V1.5" TO ROLE SEARCH_GATE;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-CLAUDE-SONNET-5-5"           TO ROLE ADVISOR;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-CLAUDE-HAIKU-5-5"            TO ROLE ADVISOR;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-CLAUDE-SONNET-5-5"           TO ROLE BRANCH_MANAGER;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-CLAUDE-HAIKU-5-5"            TO ROLE BRANCH_MANAGER;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-CLAUDE-SONNET-5-5"           TO ROLE COMPLIANCE_OFFICER;
GRANT APPLICATION ROLE SNOWFLAKE."CORTEX-MODEL-ROLE-CLAUDE-HAIKU-5-5"            TO ROLE COMPLIANCE_OFFICER;

-- Close the allowlist. Since August 2026 Snowflake allows this parameter to change only to
-- 'None', so this can't be undone by setting it back to ALL. If a role turns out to need a model,
-- grant its model role above; in an emergency, SNOWFLAKE.LOCAL.GRANT_TO_PUBLIC_APPLICATION_ROLE
-- ('APP_ROLE', 'CORTEX-MODEL-ROLE-ALL') reopens every model to every role.
ALTER ACCOUNT SET CORTEX_MODELS_ALLOWLIST = 'None';

-- Take every model away from SNOWFLAKE.PUBLIC. A plain REVOKE doesn't remove this grant; the
-- procedure does. The block checks first, so a rerun skips it, and any other error stops the run.
EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SHOW GRANTS TO APPLICATION ROLE SNOWFLAKE.PUBLIC;
  SELECT COUNT(*) INTO :n FROM TABLE(RESULT_SCAN(LAST_QUERY_ID())) WHERE "name" ILIKE '%CORTEX-MODEL-ROLE-ALL%';
  IF (n = 0) THEN
    RETURN 'Skipped: SNOWFLAKE.PUBLIC no longer holds CORTEX-MODEL-ROLE-ALL';
  END IF;
  CALL SNOWFLAKE.LOCAL.REVOKE_FROM_PUBLIC_APPLICATION_ROLE('APP_ROLE', 'CORTEX-MODEL-ROLE-ALL');
  RETURN 'Revoked CORTEX-MODEL-ROLE-ALL from SNOWFLAKE.PUBLIC';
END;
$$;

-- The review app runs with its owner's rights. READ SESSION lets row access policies see the
-- viewer through CURRENT_USER() (README: Why Cortex, Streamlit review queue).
GRANT READ SESSION ON ACCOUNT TO ROLE REVIEW_APP;

-- The drafting service owns and runs the drafting task.
GRANT EXECUTE TASK ON ACCOUNT TO ROLE DRAFTING_SERVICE;

------------------------------------------------------------------------------------------
-- Resource monitors: 48 credits a month across the five warehouses, out of the trial's
-- $400 (about 133 credits at $3 a credit). Each one emails account admins at 75%, stops new
-- queries at 100%, and cancels running ones at 110%.
-- CREATE sets the monthly cycle once; ALTER keeps quotas and triggers in line on a rerun.
------------------------------------------------------------------------------------------
CREATE RESOURCE MONITOR IF NOT EXISTS TRANSFORM_WH_MONITOR WITH CREDIT_QUOTA = 20 FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;
CREATE RESOURCE MONITOR IF NOT EXISTS AI_WH_MONITOR        WITH CREDIT_QUOTA = 10 FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;
CREATE RESOURCE MONITOR IF NOT EXISTS APP_WH_MONITOR       WITH CREDIT_QUOTA = 8  FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;
CREATE RESOURCE MONITOR IF NOT EXISTS INGEST_WH_MONITOR    WITH CREDIT_QUOTA = 5  FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;
CREATE RESOURCE MONITOR IF NOT EXISTS ADMIN_WH_MONITOR     WITH CREDIT_QUOTA = 5  FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;

ALTER RESOURCE MONITOR TRANSFORM_WH_MONITOR SET CREDIT_QUOTA = 20
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;
ALTER RESOURCE MONITOR AI_WH_MONITOR SET CREDIT_QUOTA = 10
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;
ALTER RESOURCE MONITOR APP_WH_MONITOR SET CREDIT_QUOTA = 8
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;
ALTER RESOURCE MONITOR INGEST_WH_MONITOR SET CREDIT_QUOTA = 5
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;
ALTER RESOURCE MONITOR ADMIN_WH_MONITOR SET CREDIT_QUOTA = 5
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;

ALTER WAREHOUSE TRANSFORM_WH SET RESOURCE_MONITOR = TRANSFORM_WH_MONITOR;
ALTER WAREHOUSE AI_WH        SET RESOURCE_MONITOR = AI_WH_MONITOR;
ALTER WAREHOUSE APP_WH       SET RESOURCE_MONITOR = APP_WH_MONITOR;
ALTER WAREHOUSE INGEST_WH    SET RESOURCE_MONITOR = INGEST_WH_MONITOR;
ALTER WAREHOUSE ADMIN_WH     SET RESOURCE_MONITOR = ADMIN_WH_MONITOR;

------------------------------------------------------------------------------------------
-- Account budget: covers what resource monitors can't, such as Snowpipe Streaming,
-- serverless tasks and Cortex. 100 credits a month. A budget warns; it never stops anything.
------------------------------------------------------------------------------------------
-- Activating an active budget fails with BUDGET_ALREADY_ACTIVATED, which a rerun expects.
-- Any other error stops the run.
EXECUTE IMMEDIATE $$
BEGIN
  CALL SNOWFLAKE.LOCAL.ACCOUNT_ROOT_BUDGET!ACTIVATE();
  RETURN 'Activated the account budget';
EXCEPTION
  WHEN OTHER THEN
    IF (CONTAINS(SQLERRM, 'BUDGET_ALREADY_ACTIVATED')) THEN
      RETURN 'Skipped: the account budget was already active';
    END IF;
    RAISE;
END;
$$;

CALL SNOWFLAKE.LOCAL.ACCOUNT_ROOT_BUDGET!SET_SPENDING_LIMIT(100);

-- Budget emails go only to verified addresses of users in the account. If they can't be
-- set, the rest of step 1 still works, so the block reports a WARN with the error instead
-- of stopping, and snowflake/run_step1.sh lists it at the end.
EXECUTE IMMEDIATE $$
BEGIN
  CALL SNOWFLAKE.LOCAL.ACCOUNT_ROOT_BUDGET!SET_EMAIL_NOTIFICATIONS('<% admin_email %>');
  RETURN 'Budget alerts go to <% admin_email %>';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'WARN: budget alerts are not set, so nothing will warn you about serverless or AI spend. '
      || 'If <% admin_email %> is not verified, verify it in Snowsight and rerun 07. '
      || 'Error ' || SQLCODE || ' (' || SQLSTATE || '): ' || SQLERRM;
END;
$$;
