{{ config(
    schema='silver',
    materialized='table'
) }}

{#
  Every paragraph of Item 1A and Item 7 in each company's two 10-Ks, diffed against the prior
  10-K and matched to the risk themes, with no AI at all (AI layer plan, Decision 5, 1 and 2; step
  4 build plan, step 3).

  - Paragraphs are the item's lines, as the listing gives them, trimmed, of at least
    filing_paragraph_min_chars (default 80) characters, so headings and table fragments drop out.
    The same 1,500,000 character cap as FILING_CHUNKS applies.
  - Normalized: lower case, every number masked as #, punctuation to spaces, spaces collapsed. So
    a paragraph whose only change is this year's figures or dates hashes the same as last year's.
  - On the latest 10-K (recency 1), a paragraph whose hash is in the prior 10-K's same item is
    unchanged. Any other is changed and is compared with the prior 10-K by word overlap: the share
    of its distinct words, four letters or more, found in its closest prior paragraph. At or above
    edited_overlap_min (default 0.6) it is edited, below it is new.
  - Overlap uses an inverted index on words, not a cross join, and ignores words found in more than
    filing_overlap_max_df (default 40) prior paragraphs, which are boilerplate and would multiply
    the join. A company's first 10-K in the listing has no prior: every paragraph is new.
  - Prior 10-K paragraphs (recency 2) carry status prior and exist only for the diff.
  - Themes: each risk_themes key phrase matched at the start of a word, in the lower-cased text with
    numbers kept, so "section 301" matches.
  - Public data: no household, no row policy.
#}

{%- set min_chars = var('filing_paragraph_min_chars', 80) -%}
{%- set overlap_min = var('edited_overlap_min', 0.6) -%}
{%- set max_df = var('filing_overlap_max_df', 40) -%}

WITH paragraphs AS (
    SELECT
        f.ticker,
        f.cik,
        f.adsh,
        f.filed_date,
        f.fiscal_year,
        f.recency,
        i.item,
        s.index                                                     AS paragraph_index,
        TRIM(s.value)                                               AS paragraph_text
    FROM {{ ref('filings') }} AS f
    JOIN {{ ref('stg_marketplace__filing_items') }} AS i ON i.adsh = f.adsh,
    LATERAL SPLIT_TO_TABLE(LEFT(i.item_text, {{ var('filing_item_max_chars') }}), '\n') AS s
    WHERE LENGTH(TRIM(s.value)) >= {{ min_chars }}
),

normalized AS (
    SELECT
        p.*,
        p.adsh || ':' || p.item || ':' || p.paragraph_index        AS paragraph_id,
        TRIM(REGEXP_REPLACE(REGEXP_REPLACE(REGEXP_REPLACE(LOWER(p.paragraph_text),
            '[0-9]+([.,][0-9]+)*', '#'), '[^a-z#]+', ' '), ' +', ' '))            AS normalized_text,
        ' ' || TRIM(REGEXP_REPLACE(LOWER(p.paragraph_text), '[^a-z0-9]+', ' '))   AS match_text
    FROM paragraphs AS p
),

hashed AS (
    SELECT n.*, MD5(n.normalized_text) AS paragraph_hash
    FROM normalized AS n
),

prior_hashes AS (
    SELECT DISTINCT cik, item, paragraph_hash
    FROM hashed
    WHERE recency = 2
),

has_prior AS (
    SELECT DISTINCT cik FROM hashed WHERE recency = 2
),

latest AS (
    SELECT
        h.*,
        ph.paragraph_hash IS NOT NULL                               AS hash_in_prior
    FROM hashed AS h
    LEFT JOIN prior_hashes AS ph
        ON ph.cik = h.cik AND ph.item = h.item AND ph.paragraph_hash = h.paragraph_hash
    WHERE h.recency = 1
),

-- Distinct words of four letters or more, for the changed latest paragraphs and all prior ones.
words AS (
    SELECT DISTINCT h.cik, h.item, h.recency, h.paragraph_id, w.value::VARCHAR AS word
    FROM hashed AS h
    LEFT JOIN latest AS l ON l.paragraph_id = h.paragraph_id,
    LATERAL SPLIT_TO_TABLE(h.normalized_text, ' ') AS w
    WHERE LENGTH(w.value) >= 4
      AND (h.recency = 2 OR NOT l.hash_in_prior)
),

prior_words AS (
    SELECT cik, item, paragraph_id, word
    FROM words
    WHERE recency = 2
    QUALIFY COUNT(*) OVER (PARTITION BY cik, item, word) <= {{ max_df }}
),

changed_words AS (
    SELECT cik, item, paragraph_id, word, COUNT(*) OVER (PARTITION BY paragraph_id) AS word_count
    FROM words
    WHERE recency = 1
),

overlap AS (
    SELECT
        c.paragraph_id,
        pw.paragraph_id                                             AS prior_paragraph_id,
        COUNT(*) / MAX(c.word_count)                                AS word_overlap
    FROM changed_words AS c
    JOIN prior_words AS pw ON pw.cik = c.cik AND pw.item = c.item AND pw.word = c.word
    GROUP BY c.paragraph_id, pw.paragraph_id
    QUALIFY ROW_NUMBER() OVER (PARTITION BY c.paragraph_id ORDER BY word_overlap DESC, prior_paragraph_id) = 1
),

phrases AS (
    SELECT t.theme, LOWER(TRIM(p.value::VARCHAR)) AS phrase
    FROM {{ ref('risk_themes') }} AS t,
    LATERAL SPLIT_TO_TABLE(t.key_phrases, '|') AS p
    WHERE TRIM(p.value) <> ''
),

theme_matches AS (
    SELECT h.paragraph_id, ARRAY_AGG(DISTINCT ph.theme) WITHIN GROUP (ORDER BY ph.theme) AS themes
    FROM hashed AS h
    JOIN phrases AS ph ON CONTAINS(h.match_text, ' ' || ph.phrase)
    GROUP BY h.paragraph_id
)

SELECT
    h.paragraph_id,
    h.ticker,
    h.cik,
    h.adsh,
    h.filed_date,
    h.fiscal_year,
    h.recency,
    h.item,
    h.paragraph_index,
    h.paragraph_text,
    h.paragraph_hash,
    CASE
        WHEN h.recency = 2 THEN 'prior'
        WHEN l.hash_in_prior THEN 'unchanged'
        WHEN hp.cik IS NULL THEN 'new'
        WHEN COALESCE(o.word_overlap, 0) >= {{ overlap_min }} THEN 'edited'
        ELSE 'new'
    END                                                             AS status,
    o.prior_paragraph_id                                            AS closest_prior_paragraph_id,
    o.word_overlap                                                  AS closest_prior_overlap,
    COALESCE(tm.themes, ARRAY_CONSTRUCT())                          AS themes
FROM hashed AS h
LEFT JOIN latest AS l ON l.paragraph_id = h.paragraph_id
LEFT JOIN has_prior AS hp ON hp.cik = h.cik
LEFT JOIN overlap AS o ON o.paragraph_id = h.paragraph_id
LEFT JOIN theme_matches AS tm ON tm.paragraph_id = h.paragraph_id
