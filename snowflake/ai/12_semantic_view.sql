-- Step 4, step 7: the semantic view the assistant's text-to-SQL tool queries (README, AI layer).
--
-- WEALTH.AI.WEALTH_SEMANTIC sits over the governed GOLD secure views, never the _BASE tables, so
-- each view's household filter (GOVERNANCE.ACCESS.MY_HOUSEHOLDS) and masking still apply. It is a
-- caller's-rights semantic view (EXECUTE AS CALLER, preview): queries run as the person asking. The
-- probe showed both kinds filter for the caller over these views; caller's rights is the stricter
-- of the two and is what the design names.
--
-- Left out on purpose: tax ID, date of birth, email and phone. The assistant answers questions
-- about books, accounts and markets; it has no reason to put personal identifiers into a prompt.
-- Account numbers stay in, masked by role as the gold views mask them.
--
-- Clause order matters: COMMENT, EXECUTE AS CALLER, AI_SQL_GENERATION, AI_VERIFIED_QUERIES.
-- Rerunnable: CREATE OR REPLACE, then the grants again (a replace drops them).

USE ROLE TRANSFORM_SERVICE;
USE WAREHOUSE TRANSFORM_WH;

CREATE OR REPLACE SEMANTIC VIEW WEALTH.AI.WEALTH_SEMANTIC
  TABLES (
    households AS WEALTH.GOLD.HOUSEHOLDS PRIMARY KEY (household_id)
      WITH SYNONYMS = ('household', 'family', 'relationship', 'client household', 'book')
      COMMENT = 'Each household the user may see: advisor, branch, risk profile, concentration limit and latest assets.',
    clients AS WEALTH.GOLD.CLIENTS PRIMARY KEY (client_id)
      WITH SYNONYMS = ('client', 'customer', 'account holder')
      COMMENT = 'Each client the user may see, current record. Deleted clients are kept with is_active false.',
    accounts AS WEALTH.GOLD.ACCOUNTS
      WITH SYNONYMS = ('account', 'portfolio')
      COMMENT = 'Each account, open or closed. The account number is masked according to role.',
    holdings AS WEALTH.GOLD.HOLDINGS_DAILY
      WITH SYNONYMS = ('positions', 'holdings', 'what they own')
      COMMENT = 'Every account''s holdings at each day''s close, one row per business date, account and ticker.',
    transactions AS WEALTH.GOLD.TRANSACTIONS PRIMARY KEY (transaction_id)
      WITH SYNONYMS = ('trades', 'activity', 'cash flows')
      COMMENT = 'Every transaction: buys, sells, deposits, withdrawals, dividends, interest and fees.',
    performance AS WEALTH.GOLD.PERFORMANCE_DAILY PRIMARY KEY (household_id, business_date)
      WITH SYNONYMS = ('returns', 'performance')
      COMMENT = 'Each household''s market value, net flows and time-weighted returns per business date, net of fees. Returns are fractions: 0.012 is 1.2%.',
    allocation AS WEALTH.GOLD.ALLOCATION PRIMARY KEY (household_id, asset_class)
      WITH SYNONYMS = ('asset allocation', 'drift', 'target allocation')
      COMMENT = 'Each household''s actual weight by asset class on the latest business date against its target. All in percent.',
    fees AS WEALTH.GOLD.FEES PRIMARY KEY (household_id, quarter_start)
      WITH SYNONYMS = ('billing', 'advisory fees')
      COMMENT = 'Each household''s quarterly fee, due and charged.',
    securities AS WEALTH.GOLD.SECURITIES PRIMARY KEY (ticker)
      WITH SYNONYMS = ('stocks', 'funds', 'companies', 'securities')
      COMMENT = 'Public reference data: every security in the universe.'
  )
  RELATIONSHIPS (
    clients_to_households      AS clients (household_id)      REFERENCES households,
    accounts_to_households     AS accounts (household_id)     REFERENCES households,
    holdings_to_households     AS holdings (household_id)     REFERENCES households,
    holdings_to_securities     AS holdings (ticker)           REFERENCES securities,
    transactions_to_households AS transactions (household_id) REFERENCES households,
    transactions_to_securities AS transactions (ticker)       REFERENCES securities,
    performance_to_households  AS performance (household_id)  REFERENCES households,
    allocation_to_households   AS allocation (household_id)   REFERENCES households,
    fees_to_households         AS fees (household_id)         REFERENCES households
  )
  FACTS (
    households.aum AS aum COMMENT = 'Market value of all the household''s accounts at the latest business date.',
    holdings.quantity AS quantity COMMENT = 'Shares or units held.',
    holdings.price AS price COMMENT = 'The day''s close; 1.00 for cash.',
    holdings.market_value AS market_value COMMENT = 'A position''s market value at the day''s close.',
    holdings.cost_basis AS cost_basis COMMENT = 'A position''s cost basis.',
    holdings.unrealized_gain AS unrealized_gain COMMENT = 'A position''s unrealized gain.',
    holdings.weight_in_household_pct AS weight_in_household_pct
      COMMENT = 'A position''s share of its household''s assets that day, in percent. Summed over a household''s accounts, the household''s weight in the security.',
    transactions.quantity AS quantity COMMENT = 'Shares or units traded.',
    transactions.price AS price COMMENT = 'Trade price.',
    transactions.amount AS amount COMMENT = 'Signed amount: negative for BUY, WITHDRAWAL and FEE; positive otherwise.',
    performance.market_value AS market_value COMMENT = 'Household market value at the close.',
    performance.net_flows AS net_flows COMMENT = 'Deposits minus withdrawals that day.',
    performance.daily_return AS daily_return COMMENT = 'Daily return, a fraction.',
    performance.month_to_date_return AS month_to_date_return COMMENT = 'Month-to-date return, a fraction.',
    performance.quarter_to_date_return AS quarter_to_date_return COMMENT = 'Quarter-to-date return, a fraction.',
    performance.year_to_date_return AS year_to_date_return COMMENT = 'Year-to-date return, a fraction.',
    performance.since_start_return AS since_start_return COMMENT = 'Return since the history''s first day, a fraction.',
    allocation.market_value AS market_value COMMENT = 'Market value in the asset class.',
    allocation.actual_pct AS actual_pct COMMENT = 'Actual weight, in percent.',
    allocation.target_pct AS target_pct COMMENT = 'Target weight, in percent.',
    allocation.drift_pct AS drift_pct COMMENT = 'Actual minus target, in percentage points.',
    fees.aum AS aum COMMENT = 'The assets the fee is charged on.',
    fees.annual_fee AS annual_fee COMMENT = 'The annual fee rate''s dollar amount.',
    fees.fee_due AS fee_due COMMENT = 'The fee that should have been charged.',
    fees.fee_charged AS fee_charged COMMENT = 'The fee actually charged.',
    fees.difference AS difference COMMENT = 'Charged minus due. Zero when charged correctly.'
  )
  DIMENSIONS (
    -- households
    households.household_id AS households.household_id
      WITH SYNONYMS = ('household id', 'HH id') COMMENT = 'Household identifier, like HH-00045.',
    households.household_name AS households.household_name
      WITH SYNONYMS = ('family name', 'household') COMMENT = 'The household''s name.',
    households.primary_advisor_id AS households.primary_advisor_id
      WITH SYNONYMS = ('advisor id') COMMENT = 'The household''s primary advisor, like ADV-007.',
    households.primary_advisor_name AS households.primary_advisor_name
      WITH SYNONYMS = ('advisor', 'financial advisor', 'rep') COMMENT = 'The primary advisor''s name.',
    households.branch_id AS households.branch_id COMMENT = 'The household''s branch.',
    households.branch_name AS households.branch_name
      WITH SYNONYMS = ('branch', 'office') COMMENT = 'The branch''s name.',
    households.risk_profile AS households.risk_profile
      WITH SYNONYMS = ('risk tolerance', 'risk level')
      COMMENT = 'CONSERVATIVE, MODERATE, MODERATE_GROWTH, GROWTH or AGGRESSIVE.',
    households.fee_tier AS households.fee_tier COMMENT = 'The fee tier the CRM records.',
    households.concentration_limit_pct AS households.concentration_limit_pct
      WITH SYNONYMS = ('concentration limit', 'single stock limit', 'position limit')
      COMMENT = 'The largest share of the household''s assets one stock may be, in percent.',
    households.limit_source AS households.limit_source
      COMMENT = 'Where the limit comes from: investment policy statement or firm default.',
    households.statement_effective_date AS households.statement_effective_date
      WITH SYNONYMS = ('IPS date', 'investment policy statement date')
      COMMENT = 'When the household''s investment policy statement took effect.',
    households.aum_as_of AS households.aum_as_of COMMENT = 'The business date the household''s AUM is at.',
    households.is_active AS households.is_active COMMENT = 'Whether the household is active.',
    -- clients
    clients.client_id AS clients.client_id COMMENT = 'Client identifier.',
    clients.household_id AS clients.household_id COMMENT = 'The client''s household.',
    clients.advisor_id AS clients.advisor_id COMMENT = 'The client''s advisor.',
    clients.first_name AS clients.first_name COMMENT = 'Client first name.',
    clients.last_name AS clients.last_name COMMENT = 'Client last name.',
    clients.risk_profile AS clients.risk_profile COMMENT = 'The client''s own risk profile.',
    clients.risk_score AS clients.risk_score COMMENT = 'The client''s risk score.',
    clients.risk_assessed_on AS clients.risk_assessed_on COMMENT = 'When the client''s risk was last assessed.',
    clients.kyc_status AS clients.kyc_status
      WITH SYNONYMS = ('know your customer status', 'KYC') COMMENT = 'Know-your-customer status: verified, pending or expired.',
    clients.kyc_verified_on AS clients.kyc_verified_on COMMENT = 'When KYC was last verified.',
    clients.is_active AS clients.is_active COMMENT = 'Whether the client is active.',
    -- accounts
    accounts.account_number AS accounts.account_number COMMENT = 'Account number, masked according to role.',
    accounts.household_id AS accounts.household_id COMMENT = 'The account''s household.',
    accounts.client_id AS accounts.client_id COMMENT = 'The account''s client; empty for a joint or trust account.',
    accounts.account_type AS accounts.account_type
      WITH SYNONYMS = ('registration', 'account kind') COMMENT = 'IRA, ROTH_IRA, TAXABLE, JOINT or TRUST.',
    accounts.model_portfolio AS accounts.model_portfolio WITH SYNONYMS = ('model') COMMENT = 'The account''s model portfolio.',
    accounts.status AS accounts.status COMMENT = 'open or closed.',
    accounts.opened_on AS accounts.opened_on COMMENT = 'When the account was opened.',
    accounts.closed_on AS accounts.closed_on COMMENT = 'When the account was closed, if it was.',
    -- holdings
    holdings.business_date AS holdings.business_date
      WITH SYNONYMS = ('as of date', 'position date') COMMENT = 'The business date of the holding. Use the latest date for current holdings.',
    holdings.household_id AS holdings.household_id COMMENT = 'The position''s household.',
    holdings.security_type AS holdings.security_type COMMENT = 'EQUITY, ETF or cash.',
    holdings.account_number AS holdings.account_number COMMENT = 'Account number, masked according to role.',
    holdings.ticker AS holdings.ticker WITH SYNONYMS = ('symbol', 'stock') COMMENT = 'The security''s ticker.',
    holdings.is_cash AS holdings.is_cash COMMENT = 'Whether the position is cash.',
    holdings.asset_class AS holdings.asset_class COMMENT = 'US_EQUITY, INTL_EQUITY, BOND or CASH.',
    holdings.sector AS holdings.sector WITH SYNONYMS = ('industry') COMMENT = 'The security''s sector.',
    -- transactions
    transactions.business_date AS transactions.business_date
      WITH SYNONYMS = ('trade date', 'transaction date') COMMENT = 'The transaction''s business date.',
    transactions.type AS transactions.type
      WITH SYNONYMS = ('activity type')
      COMMENT = 'BUY, SELL, DEPOSIT, WITHDRAWAL, DIVIDEND, INTEREST or FEE.',
    transactions.transaction_id AS transactions.transaction_id COMMENT = 'Transaction identifier.',
    transactions.household_id AS transactions.household_id COMMENT = 'The transaction''s household.',
    transactions.account_number AS transactions.account_number COMMENT = 'Account number, masked according to role.',
    transactions.traded_at AS transactions.traded_at COMMENT = 'When the trade happened, Mountain Time.',
    transactions.ticker AS transactions.ticker WITH SYNONYMS = ('symbol') COMMENT = 'The security traded, if any.',
    transactions.method AS transactions.method COMMENT = 'How money moved, for deposits and withdrawals: ACH, WIRE, CHECK or MONEY_ORDER.',
    -- performance
    performance.household_id AS performance.household_id COMMENT = 'The household.',
    performance.business_date AS performance.business_date COMMENT = 'The performance date.',
    -- allocation
    allocation.household_id AS allocation.household_id COMMENT = 'The household.',
    allocation.asset_class AS allocation.asset_class COMMENT = 'US_EQUITY, INTL_EQUITY, BOND or CASH.',
    allocation.target_source AS allocation.target_source
      COMMENT = 'Where the target comes from: investment policy statement or model portfolio.',
    allocation.as_of AS allocation.as_of COMMENT = 'The business date of the allocation.',
    -- fees
    fees.household_id AS fees.household_id COMMENT = 'The household.',
    fees.aum_date AS fees.aum_date COMMENT = 'The close whose assets the fee is charged on.',
    fees.quarter_start AS fees.quarter_start COMMENT = 'The quarter''s first trading day, when the fee is charged.',
    fees.quarter AS fees.quarter COMMENT = 'The fee quarter, like 2026-Q3.',
    fees.fee_tier AS fees.fee_tier COMMENT = 'The highest fee tier the assets reach.',
    fees.crm_fee_tier AS fees.crm_fee_tier COMMENT = 'The fee tier the CRM records.',
    -- securities
    securities.ticker AS securities.ticker COMMENT = 'Ticker.',
    securities.company_name AS securities.company_name
      WITH SYNONYMS = ('company', 'issuer', 'fund name') COMMENT = 'The company or fund name.',
    securities.security_type AS securities.security_type COMMENT = 'EQUITY or ETF.',
    securities.asset_class AS securities.asset_class COMMENT = 'The security''s asset class.',
    securities.sector AS securities.sector COMMENT = 'The security''s sector.'
  )
  METRICS (
    households.total_aum AS SUM(households.aum)
      WITH SYNONYMS = ('AUM', 'assets under management', 'book size', 'total assets')
      COMMENT = 'Market value of all accounts at the latest business date.',
    households.household_count AS COUNT(households.household_id)
      WITH SYNONYMS = ('number of households') COMMENT = 'How many households.',
    clients.client_count AS COUNT(clients.client_id)
      WITH SYNONYMS = ('number of clients') COMMENT = 'How many clients.',
    accounts.account_count AS COUNT(accounts.account_number)
      WITH SYNONYMS = ('number of accounts') COMMENT = 'How many accounts.',
    holdings.total_market_value AS SUM(holdings.market_value)
      WITH SYNONYMS = ('holding value', 'position value', 'exposure')
      COMMENT = 'Sum of position market values. Filter to one business date.',
    holdings.total_cost_basis AS SUM(holdings.cost_basis) COMMENT = 'Sum of cost basis. Filter to one business date.',
    holdings.total_unrealized_gain AS SUM(holdings.unrealized_gain)
      WITH SYNONYMS = ('unrealized gain', 'paper gain') COMMENT = 'Sum of unrealized gains. Filter to one business date.',
    holdings.household_weight_pct AS SUM(holdings.weight_in_household_pct)
      WITH SYNONYMS = ('concentration', 'position weight', 'weight in household')
      COMMENT = 'Share of a household''s assets, in percent. Group by household and ticker on one business date to compare with the concentration limit.',
    transactions.net_amount AS SUM(transactions.amount)
      WITH SYNONYMS = ('net cash flow', 'total amount') COMMENT = 'Sum of signed transaction amounts.',
    transactions.transaction_count AS COUNT(transactions.transaction_id)
      WITH SYNONYMS = ('number of trades', 'number of transactions') COMMENT = 'How many transactions.',
    performance.household_market_value AS SUM(performance.market_value)
      COMMENT = 'Household market value at the close. Filter to one business date.',
    performance.total_net_flows AS SUM(performance.net_flows)
      WITH SYNONYMS = ('net deposits', 'contributions') COMMENT = 'Deposits minus withdrawals.',
    performance.avg_daily_return AS AVG(performance.daily_return) COMMENT = 'Daily return as a fraction. Use per household and date.',
    performance.mtd_return AS AVG(performance.month_to_date_return) WITH SYNONYMS = ('MTD return') COMMENT = 'Month-to-date return as a fraction. Use per household and date.',
    performance.qtd_return AS AVG(performance.quarter_to_date_return) WITH SYNONYMS = ('QTD return') COMMENT = 'Quarter-to-date return as a fraction. Use per household and date.',
    performance.ytd_return AS AVG(performance.year_to_date_return) WITH SYNONYMS = ('YTD return', 'return this year') COMMENT = 'Year-to-date return as a fraction. Use per household on the latest date.',
    performance.cumulative_return AS AVG(performance.since_start_return) WITH SYNONYMS = ('inception return', 'cumulative return') COMMENT = 'Return since the history''s first day, as a fraction.',
    allocation.total_actual_pct AS SUM(allocation.actual_pct) COMMENT = 'Actual weight of the asset class, in percent.',
    allocation.total_target_pct AS SUM(allocation.target_pct) COMMENT = 'Target weight of the asset class, in percent.',
    allocation.total_drift_pct AS SUM(allocation.drift_pct)
      WITH SYNONYMS = ('drift', 'deviation from target', 'off target') COMMENT = 'Actual minus target, in percentage points.',
    fees.total_fee_due AS SUM(fees.fee_due) COMMENT = 'The fee the household should have been charged.',
    fees.total_fee_charged AS SUM(fees.fee_charged) WITH SYNONYMS = ('fees billed') COMMENT = 'The fee actually charged.',
    fees.total_fee_difference AS SUM(fees.difference)
      WITH SYNONYMS = ('billing error', 'overcharge', 'undercharge') COMMENT = 'Charged minus due. Zero when charged correctly.'
  )
  COMMENT = 'Governed semantic layer for the wealth assistant over GOLD secure views. Caller''s rights: every answer covers only the households the person asking may see.'
  EXECUTE AS CALLER
  AI_SQL_GENERATION 'Returns are fractions: 0.012 means 1.2%; show them as percentages. Percent columns (weights, limits, allocation, drift) are already in percent. Holdings and performance have one row per business date: for "current" or "now", filter to the latest business_date in that table, and never sum market values across dates. AUM in households is already at the latest date. A concentration breach is a household''s summed weight in one non-cash ticker above its concentration_limit_pct on the latest date. Transaction amounts are signed: negative for BUY, WITHDRAWAL and FEE. Every query is limited to the households the user may see; if nothing comes back, say the user has no matching households rather than guessing.'
  AI_VERIFIED_QUERIES (
    vq_total_aum AS (
      QUESTION 'What is my total AUM?'
      SQL 'SELECT SUM(aum) AS total_aum, COUNT(*) AS households FROM __households WHERE is_active'
    ),
    vq_list_households AS (
      QUESTION 'List my households with their AUM and risk profile.'
      SQL 'SELECT household_id, household_name, risk_profile, aum, aum_as_of FROM __households ORDER BY aum DESC'
    ),
    vq_top_households AS (
      QUESTION 'Who are my ten largest households?'
      SQL 'SELECT household_id, household_name, aum FROM __households ORDER BY aum DESC LIMIT 10'
    ),
    vq_aum_by_advisor AS (
      QUESTION 'What is AUM by advisor in my branch?'
      SQL 'SELECT branch_name, primary_advisor_name, COUNT(*) AS households, SUM(aum) AS aum FROM __households GROUP BY branch_name, primary_advisor_name ORDER BY aum DESC'
    ),
    vq_ytd_returns AS (
      QUESTION 'What is each household''s year-to-date return?'
      SQL 'SELECT h.household_id, h.household_name, p.year_to_date_return FROM __performance AS p JOIN __households AS h ON p.household_id = h.household_id WHERE p.business_date = (SELECT MAX(business_date) FROM __performance) ORDER BY p.year_to_date_return DESC'
    ),
    vq_negative_ytd AS (
      QUESTION 'Which households are down this year?'
      SQL 'SELECT h.household_id, h.household_name, p.year_to_date_return FROM __performance AS p JOIN __households AS h ON p.household_id = h.household_id WHERE p.business_date = (SELECT MAX(business_date) FROM __performance) AND p.year_to_date_return < 0 ORDER BY p.year_to_date_return'
    ),
    vq_concentration_breaches AS (
      QUESTION 'Which households breach their concentration limit?'
      SQL 'SELECT h.household_id, h.household_name, x.ticker, x.weight_pct, h.concentration_limit_pct FROM (SELECT household_id, ticker, SUM(weight_in_household_pct) AS weight_pct FROM __holdings WHERE business_date = (SELECT MAX(business_date) FROM __holdings) AND NOT is_cash GROUP BY household_id, ticker) AS x JOIN __households AS h ON x.household_id = h.household_id WHERE x.weight_pct > h.concentration_limit_pct ORDER BY x.weight_pct - h.concentration_limit_pct DESC'
    ),
    vq_largest_positions AS (
      QUESTION 'What are the largest positions in household HH-00045?'
      SQL 'SELECT ticker, SUM(market_value) AS market_value, SUM(weight_in_household_pct) AS weight_pct FROM __holdings WHERE household_id = ''HH-00045'' AND business_date = (SELECT MAX(business_date) FROM __holdings) GROUP BY ticker ORDER BY market_value DESC LIMIT 10'
    ),
    vq_sector_exposure AS (
      QUESTION 'What is my book''s exposure by sector?'
      SQL 'SELECT sector, SUM(market_value) AS market_value FROM __holdings WHERE business_date = (SELECT MAX(business_date) FROM __holdings) AND NOT is_cash GROUP BY sector ORDER BY market_value DESC'
    ),
    vq_ticker_holders AS (
      QUESTION 'Which of my households hold AAPL and how much?'
      SQL 'SELECT h.household_id, h.household_name, SUM(x.market_value) AS market_value, SUM(x.weight_in_household_pct) AS weight_pct FROM __holdings AS x JOIN __households AS h ON x.household_id = h.household_id WHERE x.ticker = ''AAPL'' AND x.business_date = (SELECT MAX(business_date) FROM __holdings) GROUP BY h.household_id, h.household_name ORDER BY market_value DESC'
    ),
    vq_allocation_drift AS (
      QUESTION 'Which households have drifted more than 5 points from their target allocation?'
      SQL 'SELECT h.household_id, h.household_name, a.asset_class, a.actual_pct, a.target_pct, a.drift_pct FROM __allocation AS a JOIN __households AS h ON a.household_id = h.household_id WHERE ABS(a.drift_pct) > 5 ORDER BY ABS(a.drift_pct) DESC'
    ),
    vq_fee_errors AS (
      QUESTION 'Were any households charged the wrong fee?'
      SQL 'SELECT f.household_id, h.household_name, f.quarter, f.fee_due, f.fee_charged, f.difference FROM __fees AS f JOIN __households AS h ON f.household_id = h.household_id WHERE f.difference <> 0 ORDER BY ABS(f.difference) DESC'
    ),
    vq_monthly_flows AS (
      QUESTION 'What were deposits and withdrawals by month?'
      SQL 'SELECT DATE_TRUNC(''month'', business_date) AS month, SUM(IFF(type = ''DEPOSIT'', amount, 0)) AS deposits, SUM(IFF(type = ''WITHDRAWAL'', amount, 0)) AS withdrawals FROM __transactions WHERE type IN (''DEPOSIT'', ''WITHDRAWAL'') GROUP BY month ORDER BY month'
    ),
    vq_recent_trades AS (
      QUESTION 'Show trades in the last 30 days.'
      SQL 'SELECT business_date, household_id, type, ticker, quantity, price, amount FROM __transactions WHERE type IN (''BUY'', ''SELL'') AND business_date >= (SELECT MAX(business_date) FROM __transactions) - 30 ORDER BY business_date DESC'
    ),
    vq_kyc AS (
      QUESTION 'Which clients do not have verified KYC?'
      SQL 'SELECT c.client_id, c.first_name, c.last_name, c.household_id, c.kyc_status, c.kyc_verified_on FROM __clients AS c WHERE c.is_active AND c.kyc_status <> ''verified'' ORDER BY c.kyc_verified_on'
    ),
    vq_accounts_by_type AS (
      QUESTION 'How many open accounts do I have by type?'
      SQL 'SELECT account_type, COUNT(*) AS accounts FROM __accounts WHERE status = ''open'' GROUP BY account_type ORDER BY accounts DESC'
    ),
    vq_household_history AS (
      QUESTION 'How has household HH-00045''s value changed by month?'
      SQL 'SELECT DATE_TRUNC(''month'', business_date) AS month, MAX_BY(market_value, business_date) AS month_end_value, SUM(net_flows) AS net_flows FROM __performance WHERE household_id = ''HH-00045'' GROUP BY month ORDER BY month'
    )
  );

-- Managed-access schema: the schema owner (SYSADMIN) grants. SELECT lets a role query the view
-- (and the agent's text-to-SQL tool use it); REFERENCES lets it read the definition.
USE ROLE SYSADMIN;
GRANT SELECT, REFERENCES ON SEMANTIC VIEW WEALTH.AI.WEALTH_SEMANTIC TO ROLE ADVISOR;
GRANT SELECT, REFERENCES ON SEMANTIC VIEW WEALTH.AI.WEALTH_SEMANTIC TO ROLE BRANCH_MANAGER;
GRANT SELECT, REFERENCES ON SEMANTIC VIEW WEALTH.AI.WEALTH_SEMANTIC TO ROLE COMPLIANCE_OFFICER;
