{{ config(
    schema='silver',
    materialized='view'
) }}

{#
  One row per company, latest 10-K and risk theme (AI layer plan, Decision 5; step 4 build plan,
  step 3). Gold's FILING_RISK_THEMES serves it. A view over stored answers, so tuning costs no
  model call.

  - present: the latest 10-K has a paragraph matching one of the theme's key phrases. Keyword only:
    unchanged paragraphs are never classified.
  - new_language: at least one changed paragraph is confirmed for the theme (keyword and
    AI_CLASSIFY agree).
  - The stage counts show what each filter removed: matched paragraphs, of them changed, of them
    confirmed.
  - The summary, key phrases and cited paragraph IDs come from the latest FILING_THEME_SUMMARIES
    answer for the company and theme, shown only while the theme still has confirmed paragraphs.
  - Public data: no household, no row policy.
#}

WITH latest_filings AS (
    SELECT ticker, cik, company_name, adsh, filed_date, fiscal_year
    FROM {{ ref('filings') }}
    WHERE recency = 1
),

stage_counts AS (
    SELECT
        p.adsh,
        t.value::VARCHAR                                            AS theme,
        COUNT(*)                                                    AS matched_paragraphs,
        COUNT_IF(p.status IN ('edited', 'new'))                     AS changed_matched_paragraphs
    FROM {{ ref('filing_paragraphs') }} AS p,
    LATERAL FLATTEN(INPUT => p.themes) AS t
    WHERE p.recency = 1
    GROUP BY p.adsh, t.value::VARCHAR
),

confirmed AS (
    SELECT
        adsh,
        theme,
        COUNT(*)                                                    AS confirmed_paragraphs
    FROM {{ ref('filing_theme_confirmed') }}
    GROUP BY adsh, theme
),

summaries AS (
    SELECT
        s.adsh,
        s.theme,
        s.input_hash,
        s.paragraph_ids,
        s.response,
        IFF(IS_OBJECT(s.response:structured_output[0]:raw_message),
            s.response:structured_output[0]:raw_message,
            TRY_PARSE_JSON(s.response:structured_output[0]:raw_message::VARCHAR))  AS answer
    FROM {{ ref('filing_theme_summaries') }} AS s
    QUALIFY ROW_NUMBER() OVER (PARTITION BY s.adsh, s.theme ORDER BY s.summarized_at DESC) = 1
)

SELECT
    f.ticker,
    f.cik,
    f.company_name,
    f.adsh,
    f.filed_date,
    f.fiscal_year,
    t.theme,
    t.label                                                         AS theme_label,
    COALESCE(sc.matched_paragraphs, 0) > 0                          AS present,
    COALESCE(c.confirmed_paragraphs, 0) > 0                         AS new_language,
    COALESCE(sc.matched_paragraphs, 0)                              AS matched_paragraphs,
    COALESCE(sc.changed_matched_paragraphs, 0)                      AS changed_matched_paragraphs,
    COALESCE(c.confirmed_paragraphs, 0)                             AS confirmed_paragraphs,
    s.answer:summary::VARCHAR                                       AS summary,
    s.answer:key_phrases::ARRAY                                     AS key_phrases,
    s.answer:cited_paragraph_ids::ARRAY                             AS cited_paragraph_ids,
    s.response:usage:total_tokens::NUMBER                           AS summary_tokens
FROM latest_filings AS f
CROSS JOIN {{ ref('risk_themes') }} AS t
LEFT JOIN stage_counts AS sc ON sc.adsh = f.adsh AND sc.theme = t.theme
LEFT JOIN confirmed AS c ON c.adsh = f.adsh AND c.theme = t.theme
LEFT JOIN summaries AS s ON s.adsh = f.adsh AND s.theme = t.theme AND c.confirmed_paragraphs > 0
