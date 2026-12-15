{{ config(
    schema='silver',
    tags=['ai'],
    materialized='incremental',
    incremental_strategy='append',
    full_refresh=false,
    transient=false,
    snowflake_warehouse='AI_WH'
) }}

{#
  AI_CLASSIFY's answer for each candidate paragraph, as it came back (AI layer plan, Decision 5, 3;
  step 4 build plan, step 3).

  - A candidate is a paragraph of the latest 10-K that is changed (edited or new) and matches at
    least one theme's key phrase. Unchanged paragraphs and those matching no phrase never reach a
    model.
  - One AI_CLASSIFY call per paragraph, multi-label, over every theme in risk_themes plus "None of
    these". A theme is confirmed in FILING_THEMES only where the keyword match and the model agree,
    so changing a phrase list re-reads stored answers instead of calling the model again.
  - Only the raw answer is stored, with the hash of the category list it was asked with, so a
    change to the themes' labels or descriptions sends each candidate once more, and nothing else does.
  - Each paragraph is sent at most 4,000 characters.
  - AI_CLASSIFY runs on a managed model: under model RBAC it needs one of claude-haiku-4-5,
    llama3.1-70b or pixtral-large (probe, 2026-12-11), granted to TRANSFORM_SERVICE in
    platform/07_account_after.sql.
  - ai_sample: true limits it to theme_sample_tickers() (macros/filing_themes.sql).
#}

WITH categories AS (
    SELECT
        ARRAY_APPEND(
            ARRAY_AGG(OBJECT_CONSTRUCT('label', label, 'description', description)) WITHIN GROUP (ORDER BY theme),
            OBJECT_CONSTRUCT('label', 'None of these', 'description', 'The paragraph is not mainly about any of the other themes.')
        )                                                           AS categories
    FROM {{ ref('risk_themes') }}
),

keyed AS (
    SELECT categories, MD5(TO_JSON(categories)) AS categories_hash
    FROM categories
),

candidates AS (
    SELECT p.paragraph_id, p.ticker, p.adsh, p.item, p.status, p.themes, p.paragraph_text
    FROM {{ ref('filing_paragraphs') }} AS p
    WHERE p.recency = 1
      AND p.status IN ('edited', 'new')
      AND ARRAY_SIZE(p.themes) > 0
    {% if var('ai_sample') %}
      AND {{ theme_sample_filter('p.ticker') }}
    {% endif %}
),

todo AS (
    SELECT c.*, k.categories, k.categories_hash
    FROM candidates AS c
    CROSS JOIN keyed AS k
    {% if is_incremental() %}
    WHERE (c.paragraph_id, k.categories_hash) NOT IN (SELECT paragraph_id, categories_hash FROM {{ this }})
    {% endif %}
)

SELECT
    paragraph_id,
    ticker,
    adsh,
    item,
    status,
    themes                                                          AS keyword_themes,
    categories_hash,
    AI_CLASSIFY(
        LEFT(paragraph_text, 4000),
        categories,
        {
            'task_description': 'Which risk themes is this paragraph from a company''s annual report (10-K) about? Choose every theme the paragraph substantively discusses, or None of these.',
            'output_mode': 'multi'
        }
    )                                                               AS classification,
    CURRENT_TIMESTAMP()                                             AS classified_at
FROM todo
