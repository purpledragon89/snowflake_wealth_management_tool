-- Step 4 test: the AI layer (build-plan-step4.md). Throwaway, like the earlier steps' tests.
-- snowflake/run_step4.sh runs it. To run it alone:
--   snow sql -c wealth_admin -f snowflake/tests/test_step4.sql
-- Run it as your admin login, which holds ACCOUNTADMIN and, through SYSADMIN, every custom role.
--
-- Each check prints a row starting with PASS, FAIL or SKIP and a colon. A check that expects a
-- refusal passes only on the error it names; any other error fails it and shows the error.
-- Sections are added as step 4 is built. Each SKIPs until its objects exist.
--
-- To see what a person sees, the test gives your own user temporary mapping rows, as
-- test_step1.sql does, then switches roles. Everything it makes is named ZZT4, and it removes
-- all of it first, in case an earlier run stopped partway, and again at the end.
--
-- Cost: one short AI_COMPLETE, one AI_REDACT, one AI_EXTRACT on a sentence, one embedding, and
-- AI_PARSE_DOCUMENT on one policy statement PDF, a few pages. Well under a tenth of a credit.

USE SECONDARY ROLES NONE;

------------------------------------------------------------------------------------------
-- Clean up after an earlier run
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
REVOKE USAGE ON WAREHOUSE APP_WH FROM ROLE SEARCH_GATE;

USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD WHERE advisor_id = 'ADV-ZZT4';
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_BRANCH WHERE advisor_id = 'ADV-ZZT4';

------------------------------------------------------------------------------------------
-- Step 1: model access (07_account_after.sql)
------------------------------------------------------------------------------------------
USE ROLE ACCOUNTADMIN;
USE WAREHOUSE ADMIN_WH;

SHOW PARAMETERS LIKE 'CORTEX_MODELS_ALLOWLIST' IN ACCOUNT;
SELECT IFF(UPPER(MAX("value")) = 'NONE',
  'PASS: the account model allowlist is None, so only model roles grant models',
  'FAIL: CORTEX_MODELS_ALLOWLIST is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW GRANTS TO APPLICATION ROLE SNOWFLAKE.PUBLIC;
SELECT IFF(COUNT(*) = 0,
  'PASS: SNOWFLAKE.PUBLIC no longer holds every model (CORTEX-MODEL-ROLE-ALL)',
  'FAIL: SNOWFLAKE.PUBLIC still holds CORTEX-MODEL-ROLE-ALL') AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
WHERE "name" ILIKE '%CORTEX-MODEL-ROLE-ALL%';

-- Each custom role holds exactly its model roles, no more and no fewer.
EXECUTE IMMEDIATE $$
DECLARE
  roles CURSOR FOR
    SELECT column1 AS role_name, column2 AS expected
    FROM VALUES
      ('TRANSFORM_SERVICE',  'ARCTIC-EXTRACT,ARCTIC-EXTRACT-ANSWER,ARCTIC-PARSE-DOCUMENT,CLAUDE-SONNET-4-5'),
      ('SEARCH_OWNER',       'SNOWFLAKE-ARCTIC-EMBED-M-V1.5'),
      ('ADVISOR',            'CLAUDE-HAIKU-5-5,CLAUDE-SONNET-5-5'),
      ('BRANCH_MANAGER',     'CLAUDE-HAIKU-5-5,CLAUDE-SONNET-5-5'),
      ('COMPLIANCE_OFFICER', 'CLAUDE-HAIKU-5-5,CLAUDE-SONNET-5-5'),
      ('AML_OFFICER',        ''),
      ('DRAFTING_SERVICE',   ''),
      ('INGEST_SERVICE',     ''),
      ('REVIEW_APP',         ''),
      ('SEARCH_GATE',        'SNOWFLAKE-ARCTIC-EMBED-M-V1.5');
  actual VARCHAR;
  wrong VARCHAR DEFAULT '';
BEGIN
  FOR r IN roles DO
    EXECUTE IMMEDIATE 'SHOW GRANTS TO ROLE ' || r.role_name;
    SELECT COALESCE(LISTAGG(REGEXP_SUBSTR("name", 'CORTEX-MODEL-ROLE-([^"]+)', 1, 1, 'e', 1), ',')
             WITHIN GROUP (ORDER BY REGEXP_SUBSTR("name", 'CORTEX-MODEL-ROLE-([^"]+)', 1, 1, 'e', 1)), '')
      INTO :actual
    FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
    WHERE "name" ILIKE '%CORTEX-MODEL-ROLE-%';
    IF (actual <> r.expected) THEN
      wrong := wrong || ' ' || r.role_name || ' holds [' || actual || '], expected [' || r.expected || '];';
    END IF;
  END FOR;
  IF (wrong = '') THEN
    RETURN 'PASS: each role holds exactly its model roles (transform: notes, extract, parse; search owner: embedding; business roles: the two agent candidates; the rest: none)';
  END IF;
  RETURN 'FAIL: model roles differ:' || wrong;
END;
$$;

-- Each AI function the pipeline uses still works for the transform service with only its model
-- roles. These are the functions whose models the allowlist used to cover.
USE ROLE TRANSFORM_SERVICE;
USE WAREHOUSE TRANSFORM_WH;

EXECUTE IMMEDIATE $$
DECLARE
  reply VARCHAR;
BEGIN
  SELECT AI_COMPLETE('claude-sonnet-4-5', 'Reply with the word OK.') INTO :reply;
  RETURN 'PASS: the transform service can call its notes model, claude-sonnet-4-5';
EXCEPTION
  WHEN OTHER THEN RETURN 'FAIL: the transform service cannot call claude-sonnet-4-5: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

-- A model it wasn't granted. The error text for a model refusal isn't documented, so the check
-- passes on any error that reads as an access refusal, and shows it.
EXECUTE IMMEDIATE $$
DECLARE
  reply VARCHAR;
BEGIN
  SELECT AI_COMPLETE('claude-sonnet-5-5', 'Reply with the word OK.') INTO :reply;
  RETURN 'FAIL: the transform service called claude-sonnet-5-5, a model it was not granted';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF(SQLSTATE = '42501'
               OR REGEXP_LIKE(SQLERRM, '.*(access|allow|permi|privilege|authoriz|grant).*', 'is'),
      'PASS: the transform service cannot call a model it was not granted (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: calling an ungranted model failed, but not as an access refusal: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  reply VARCHAR;
BEGIN
  SELECT AI_REDACT('Call Dana Whitfield at 212-555-0142.') INTO :reply;
  RETURN IFF(CONTAINS(reply, '555-0142'),
    'FAIL: AI_REDACT ran for the transform service but left the phone number: ' || reply,
    'PASS: AI_REDACT works for the transform service: ' || reply);
EXCEPTION
  WHEN OTHER THEN RETURN 'FAIL: AI_REDACT fails for the transform service: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  reply VARIANT;
BEGIN
  SELECT AI_EXTRACT(text => 'The household ID is HH-00045.',
                    responseFormat => {'household_id': 'What is the household ID?'}) INTO :reply;
  RETURN 'PASS: AI_EXTRACT works for the transform service: ' || reply:response:household_id::VARCHAR;
EXCEPTION
  WHEN OTHER THEN RETURN 'FAIL: AI_EXTRACT fails for the transform service: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  chars INTEGER;
BEGIN
  SELECT LENGTH(AI_PARSE_DOCUMENT(TO_FILE('@WEALTH.LANDING.DOCS_STAGE', relative_path), {'mode': 'LAYOUT'}):content::VARCHAR)
    INTO :chars
  FROM (SELECT relative_path FROM DIRECTORY(@WEALTH.LANDING.DOCS_STAGE)
        WHERE relative_path LIKE 'ips/%.pdf' ORDER BY relative_path LIMIT 1);
  RETURN IFF(chars > 0,
    'PASS: AI_PARSE_DOCUMENT works for the transform service (' || chars || ' characters from one statement)',
    'FAIL: AI_PARSE_DOCUMENT returned no text for the transform service');
EXCEPTION
  WHEN OTHER THEN RETURN 'FAIL: AI_PARSE_DOCUMENT fails for the transform service: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

USE ROLE SEARCH_OWNER;
USE WAREHOUSE AI_WH;
EXECUTE IMMEDIATE $$
DECLARE
  dims INTEGER;
BEGIN
  SELECT ARRAY_SIZE(AI_EMBED('snowflake-arctic-embed-m-v1.5', 'retirement portfolio')::ARRAY) INTO :dims;
  RETURN 'PASS: the search owner can embed with snowflake-arctic-embed-m-v1.5 (' || dims || ' dimensions)';
EXCEPTION
  WHEN OTHER THEN RETURN 'FAIL: the search owner cannot embed: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

------------------------------------------------------------------------------------------
-- Step 1: SEARCH_GATE and the grants for later steps (02, 05 and 06)
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;

-- SEARCH_GATE holds exactly these grants. Step 6 adds USAGE on the client search service and
-- the gate procedure itself, and this list with them.
SHOW GRANTS TO ROLE SEARCH_GATE;
WITH actual AS (
  SELECT "privilege" AS privilege, SPLIT_PART(REPLACE("name", '"', ''), '(', 1) AS object_name
  FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
),
expected AS (
  SELECT column1 AS privilege, column2 AS object_name
  FROM VALUES
    ('USAGE', 'WEALTH'), ('USAGE', 'WEALTH.AI'), ('CREATE PROCEDURE', 'WEALTH.AI'),
    ('USAGE', 'GOVERNANCE'), ('USAGE', 'GOVERNANCE.ACCESS'), ('SELECT', 'GOVERNANCE.ACCESS.MY_HOUSEHOLDS'),
    -- Step 6: the gate's own grants.
    ('USAGE', 'SNOWFLAKE.CORTEX_USER'), ('USAGE', 'SNOWFLAKE.CORTEX-MODEL-ROLE-SNOWFLAKE-ARCTIC-EMBED-M-V1.5'),
    ('USAGE', 'WEALTH.AI.CLIENT_DOCS_SEARCH'), ('OWNERSHIP', 'WEALTH.AI.SEARCH_CLIENT_DOCUMENTS')
),
diffs AS (
  SELECT IFF(a.privilege IS NULL, 'missing ', 'extra ')
         || COALESCE(e.privilege, a.privilege) || ' on ' || COALESCE(e.object_name, a.object_name) AS diff
  FROM expected AS e
  FULL OUTER JOIN actual AS a ON a.privilege = e.privilege AND a.object_name = e.object_name
  WHERE a.privilege IS NULL OR e.privilege IS NULL
)
SELECT IFF(COUNT(*) = 0,
  'PASS: SEARCH_GATE holds exactly its ten grants: WEALTH and WEALTH.AI usage, CREATE PROCEDURE in AI, GOVERNANCE.ACCESS usage, MY_HOUSEHOLDS, CORTEX_USER, the embedding model, the client search service and its own gate',
  'FAIL: SEARCH_GATE grants differ: ' || LISTAGG(diff, '; ')) AS result
FROM diffs;

SHOW GRANTS TO ROLE TRANSFORM_SERVICE;
SELECT IFF(COUNT(*) = 1,
  'PASS: the transform service can create the semantic view in WEALTH.AI',
  'FAIL: the transform service lacks CREATE SEMANTIC VIEW on WEALTH.AI') AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
WHERE "privilege" = 'CREATE SEMANTIC VIEW' AND REPLACE("name", '"', '') = 'WEALTH.AI';

-- What MY_HOUSEHOLDS gives SEARCH_GATE, the role the gate runs as. Inside the gate, Snowflake
-- reports SEARCH_GATE, not the caller's role, so the scope comes from the mapping alone. The
-- gate uses the caller's warehouse; this test lends SEARCH_GATE one to query with, and takes it
-- back at the end.
GRANT USAGE ON WAREHOUSE APP_WH TO ROLE SEARCH_GATE;

USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
INSERT INTO GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD (advisor_id, household_id, relationship)
  VALUES ('ADV-ZZT4', 'HH-ZZT401', 'primary');
INSERT INTO GOVERNANCE.ACCESS.ADVISOR_BRANCH (advisor_id, branch_id) VALUES ('ADV-ZZT4', 'BR-ZZT4');
SET firm_households = (SELECT COUNT(DISTINCT household_id) FROM GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD);

-- No mapping: nothing.
USE ROLE SEARCH_GATE;
USE WAREHOUSE APP_WH;
SELECT IFF(COUNT(*) = 0,
  'PASS: through the gate, a user with no mapping gets no households',
  'FAIL: through the gate, a user with no mapping gets ' || COUNT(*) || ' households') AS result
FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS;

-- An advisor: their own households, at advisor scope.
USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type, advisor_id)
  SELECT CURRENT_USER(), 'advisor', 'ADV-ZZT4';
USE ROLE SEARCH_GATE;
USE WAREHOUSE APP_WH;
SELECT IFF(LISTAGG(household_id || ':' || scope, ',') = 'HH-ZZT401:advisor',
  'PASS: through the gate, an advisor gets only their own households',
  'FAIL: through the gate, an advisor gets ' || COALESCE(LISTAGG(household_id || ':' || scope, ','), 'nothing')) AS result
FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS;

-- A branch manager: the branch's households, at branch scope.
USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type, branch_id)
  SELECT CURRENT_USER(), 'branch_manager', 'BR-ZZT4';
USE ROLE SEARCH_GATE;
USE WAREHOUSE APP_WH;
SELECT IFF(LISTAGG(household_id || ':' || scope, ',') = 'HH-ZZT401:branch',
  'PASS: through the gate, a branch manager gets the branch''s households',
  'FAIL: through the gate, a branch manager gets ' || COALESCE(LISTAGG(household_id || ':' || scope, ','), 'nothing')) AS result
FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS;

-- Compliance: every household.
USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type) SELECT CURRENT_USER(), 'compliance';
USE ROLE SEARCH_GATE;
USE WAREHOUSE APP_WH;
SELECT IFF(COUNT(*) = $firm_households AND COUNT_IF(scope <> 'firm') = 0,
  'PASS: through the gate, compliance gets every household (' || COUNT(*) || ')',
  'FAIL: through the gate, compliance gets ' || COUNT(*) || ' households of ' || $firm_households) AS result
FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS;

-- The AML officer: nothing. The AML officer has no agent, so the gate gives that scope nothing.
USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type) SELECT CURRENT_USER(), 'aml_officer';
USE ROLE SEARCH_GATE;
USE WAREHOUSE APP_WH;
SELECT IFF(COUNT(*) = 0,
  'PASS: through the gate, the AML officer''s mapping gets no households',
  'FAIL: through the gate, the AML officer''s mapping gets ' || COUNT(*) || ' households') AS result
FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS;

------------------------------------------------------------------------------------------
-- Clean up
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
REVOKE USAGE ON WAREHOUSE APP_WH FROM ROLE SEARCH_GATE;

USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD WHERE advisor_id = 'ADV-ZZT4';
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_BRANCH WHERE advisor_id = 'ADV-ZZT4';
