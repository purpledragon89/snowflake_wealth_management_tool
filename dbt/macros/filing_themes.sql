{#
  The companies the filing theme pass runs on when ai_sample is true (step 4 build plan, step 3):
  five with tariff and supply chain exposure that can be checked by hand. Override with the
  theme_sample_tickers var.
#}
{% macro theme_sample_tickers() -%}
{{- return(var('theme_sample_tickers', ['AAPL', 'CAT', 'GM', 'NKE', 'WMT'])) -}}
{%- endmacro %}

{# A SQL IN list of the sample tickers, quoted. #}
{% macro theme_sample_filter(column) -%}
{{ column }} IN ({% for t in theme_sample_tickers() %}'{{ t }}'{% if not loop.last %}, {% endif %}{% endfor %})
{%- endmacro %}
