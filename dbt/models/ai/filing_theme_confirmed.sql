{{ config(
    schema='silver',
    materialized='view'
) }}

{#
  Each changed paragraph of a latest 10-K and each theme it is confirmed for: the paragraph matches
  one of the theme's key phrases AND AI_CLASSIFY chose the theme (AI layer plan, Decision 5, 3).
  A view over stored answers, so tuning the phrase lists costs no model call. Reads the answers
  given with the current category list only.
#}

WITH current_hash AS (
    SELECT MD5(TO_JSON(ARRAY_APPEND(
        ARRAY_AGG(OBJECT_CONSTRUCT('label', label, 'description', description)) WITHIN GROUP (ORDER BY theme),
        OBJECT_CONSTRUCT('label', 'None of these', 'description', 'The paragraph is not mainly about any of the other themes.')
    ))) AS categories_hash
    FROM {{ ref('risk_themes') }}
)

SELECT
    e.paragraph_id,
    e.ticker,
    e.adsh,
    e.item,
    e.status,
    t.theme,
    p.paragraph_text
FROM {{ ref('filing_theme_extractions') }} AS e
JOIN current_hash AS h ON h.categories_hash = e.categories_hash
JOIN {{ ref('filing_paragraphs') }} AS p ON p.paragraph_id = e.paragraph_id
JOIN {{ ref('risk_themes') }} AS t
    ON ARRAY_CONTAINS(t.theme::VARIANT, p.themes)
   AND ARRAY_CONTAINS(t.label::VARIANT, e.classification:labels)
