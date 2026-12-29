/*
	TASK 1
	Annual sales by channel for 1999-2001, regions Americas, Asia, Europe.
	- amount_sold          : total sales of the channel in the region / year
	- pct_by_channels      : channel share of the region total for that year
	- pct_previous_period  : the same share for the previous year
	- pct_diff             : pct_by_channels - pct_previous_period

	Note: 1998 is read too, so 1999 rows also get a previous-period value.
	It is removed in the final SELECT.
	Column aliases are written without double quotes (coding standards),
	so "% BY CHANNELS" is named pct_by_channels, and so on.
	Percentages are kept unrounded in the CTEs and rounded only in the final
	SELECT, so pct_diff is calculated from the exact values.
*/
WITH channel_sales AS (
	-- total sales per region / year / channel
	-- grouped by id columns (names are added for the report only);
	-- text filter is case-insensitive
	SELECT	co.country_region_id,
			co.country_region,
			t.calendar_year,
			ch.channel_id,
			ch.channel_desc,
			SUM(s.amount_sold)	AS amount_sold_sum
	FROM		sh.sales		s
	INNER JOIN	sh.customers	cu	ON s.cust_id	= cu.cust_id
	INNER JOIN	sh.countries	co	ON cu.country_id	= co.country_id
	INNER JOIN	sh.times		t	ON s.time_id	= t.time_id
	INNER JOIN	sh.channels		ch	ON s.channel_id	= ch.channel_id
	WHERE	t.calendar_year BETWEEN 1998 AND 2001 AND
			UPPER(co.country_region) IN ('AMERICAS', 'ASIA', 'EUROPE')
	GROUP BY	co.country_region_id,
				co.country_region,
				t.calendar_year,
				ch.channel_id,
				ch.channel_desc
),
channel_pct AS (
	-- share of each channel in the region total of the same year (not rounded here)
	SELECT	cs.country_region_id,
			cs.country_region,
			cs.calendar_year,
			cs.channel_id,
			cs.channel_desc,
			cs.amount_sold_sum,
			100 * cs.amount_sold_sum /
				SUM(cs.amount_sold_sum) OVER (PARTITION BY cs.country_region_id, cs.calendar_year)	AS pct_by_channels
	FROM	channel_sales cs
),
channel_pct_prev AS (
	-- the same share one year earlier for the same region and channel
	SELECT	cp.country_region,
			cp.calendar_year,
			cp.channel_desc,
			cp.amount_sold_sum,
			cp.pct_by_channels,
			LAG(cp.pct_by_channels) OVER (PARTITION BY cp.country_region_id, cp.channel_id
										  ORDER BY cp.calendar_year)	AS pct_previous_period
	FROM	channel_pct cp
)
SELECT	cpp.country_region,
		cpp.calendar_year,
		cpp.channel_desc,
		TO_CHAR(ROUND(cpp.amount_sold_sum), 'FM999,999,999,990') || ' $'						AS amount_sold,
		TO_CHAR(ROUND(cpp.pct_by_channels, 2), 'FM990.00') || '%'								AS pct_by_channels,
		TO_CHAR(ROUND(cpp.pct_previous_period, 2), 'FM990.00') || '%'							AS pct_previous_period,
		TO_CHAR(ROUND(cpp.pct_by_channels - cpp.pct_previous_period, 2), 'FM990.00') || '%'	AS pct_diff
FROM	channel_pct_prev cpp
WHERE	cpp.calendar_year BETWEEN 1999 AND 2001
ORDER BY	cpp.country_region,
			cpp.calendar_year,
			cpp.channel_desc;


/*
	TASK 2
	Daily sales report for weeks 49, 50, 51 of 1999.
	- cum_sum            : running total inside each week (resets every Monday)
	- centered_3_day_avg : average of previous, current and next day;
	                       Monday  -> Sat + Sun + Mon + Tue
	                       Friday  -> Thu + Fri + Sat + Sun
	                       other   -> previous + current + next day

	To get correct values at the edges (Monday 1999-12-06 needs the weekend
	of week 48, Sunday 1999-12-26 needs Monday of week 52) the window
	functions run over weeks 48-52; only weeks 49-51 are shown at the end.

	The frames use RANGE with day intervals on the date column, so the
	window is always built from calendar days even if some day had no sales.
*/
WITH daily_sales AS (
	-- one row per day
	SELECT	t.calendar_week_number,
			t.time_id,
			t.day_name,
			SUM(s.amount_sold)	AS sales
	FROM		sh.sales	s
	INNER JOIN	sh.times	t	ON s.time_id = t.time_id
	WHERE	t.calendar_year = 1999 AND
			t.calendar_week_number BETWEEN 48 AND 52
	GROUP BY	t.calendar_week_number,
				t.time_id,
				t.day_name
),
daily_calc AS (
	SELECT	ds.calendar_week_number,
			ds.time_id,
			ds.day_name,
			ds.sales,
			-- running total within the week
			SUM(ds.sales) OVER (PARTITION BY ds.calendar_week_number
								ORDER BY ds.time_id
								RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)	AS cum_sum,
			-- centered moving average, frame depends on the day of week (ISODOW: 1 = Monday, 5 = Friday)
			CASE
				WHEN EXTRACT(ISODOW FROM ds.time_id) = 1 THEN
					AVG(ds.sales) OVER (ORDER BY ds.time_id
										RANGE BETWEEN INTERVAL '2 days' PRECEDING AND INTERVAL '1 day' FOLLOWING)
				WHEN EXTRACT(ISODOW FROM ds.time_id) = 5 THEN
					AVG(ds.sales) OVER (ORDER BY ds.time_id
										RANGE BETWEEN INTERVAL '1 day' PRECEDING AND INTERVAL '2 days' FOLLOWING)
				ELSE
					AVG(ds.sales) OVER (ORDER BY ds.time_id
										RANGE BETWEEN INTERVAL '1 day' PRECEDING AND INTERVAL '1 day' FOLLOWING)
			END																			AS centered_avg
	FROM	daily_sales ds
)
SELECT	dc.calendar_week_number,
		dc.time_id,
		dc.day_name,
		dc.sales,
		dc.cum_sum,
		ROUND(dc.centered_avg, 2)	AS centered_3_day_avg
FROM	daily_calc dc
WHERE	dc.calendar_week_number BETWEEN 49 AND 51
ORDER BY	dc.time_id;


/*
	TASK 3
	Three window functions with a frame clause: ROWS, RANGE, GROUPS.
*/

/*
	3.1 ROWS
	Monthly sales per channel in 2000 with a 3-month moving average.

	Why ROWS: after GROUP BY there is exactly one row per channel and month,
	and the ORDER BY key (calendar_month_number) is unique inside a channel.
	"The current month and the two before it" is therefore literally
	"the current row and the two physical rows before it", which is what
	ROWS counts. ROWS is also the cheapest frame type, because the engine
	does not need to look for peer rows.
*/
WITH monthly_sales AS (
	SELECT	ch.channel_id,
			ch.channel_desc,
			t.calendar_month_number,
			SUM(s.amount_sold)	AS amount_sold_sum
	FROM		sh.sales	s
	INNER JOIN	sh.times	t	ON s.time_id	= t.time_id
	INNER JOIN	sh.channels	ch	ON s.channel_id	= ch.channel_id
	WHERE	t.calendar_year = 2000
	GROUP BY	ch.channel_id,
				ch.channel_desc,
				t.calendar_month_number
)
SELECT	ms.channel_desc,
		ms.calendar_month_number,
		ms.amount_sold_sum,
		ROUND(AVG(ms.amount_sold_sum) OVER (PARTITION BY ms.channel_id
											ORDER BY ms.calendar_month_number
											ROWS BETWEEN 2 PRECEDING AND CURRENT ROW), 2)	AS moving_3_month_avg
FROM	monthly_sales ms
ORDER BY	ms.channel_desc,
			ms.calendar_month_number;


/*
	3.2 RANGE
	Daily sales in Q1 2000 with a rolling 7-day total
	(current day + the 6 calendar days before it).

	Why RANGE: the window is defined by a VALUE distance on the ORDER BY
	column (a date interval), not by a number of rows. If some day had
	no sales, that day simply has no row; ROWS BETWEEN 6 PRECEDING would
	then reach further back than 7 calendar days, while RANGE with
	INTERVAL '6 days' always covers exactly one calendar week.
*/
WITH daily_sales AS (
	SELECT	t.time_id,
			SUM(s.amount_sold)	AS amount_sold_sum
	FROM		sh.sales	s
	INNER JOIN	sh.times	t	ON s.time_id = t.time_id
	WHERE	t.calendar_year = 2000 AND
			t.calendar_quarter_number = 1
	GROUP BY	t.time_id
)
SELECT	ds.time_id,
		ds.amount_sold_sum,
		SUM(ds.amount_sold_sum) OVER (ORDER BY ds.time_id
									  RANGE BETWEEN INTERVAL '6 days' PRECEDING AND CURRENT ROW)	AS rolling_7_day_sum
FROM	daily_sales ds
ORDER BY	ds.time_id;

/*
	3.3 GROUPS
	Individual sales of one product (5MP Telephoto Digital Camera)
	in December 2001. The product is filtered by name, not by a hardcoded id.
	For every sale: total sold on the current sale date and on the two
	previous dates on which this product was actually sold.

	Why GROUPS: the rows are single sales, so one date can have many rows
	(peers with the same time_id), and the number of rows per date varies.
	- ROWS BETWEEN 2 PRECEDING would cut a date in the middle and give
	  different results for rows of the same day.
	- RANGE INTERVAL '2 days' would count calendar days, including days
	  with no sales of this product.
	GROUPS counts distinct ORDER BY values (peer groups), so
	"2 PRECEDING" means "the two previous sale dates", and all rows of the
	same date always get the same value.
*/
SELECT	p.prod_name,
		s.time_id,
		s.cust_id,
		s.amount_sold,
		SUM(s.amount_sold) OVER (ORDER BY s.time_id
								 GROUPS BETWEEN 2 PRECEDING AND CURRENT ROW)	AS last_3_sale_dates_sum
FROM		sh.sales	s
INNER JOIN	sh.products	p	ON s.prod_id = p.prod_id
WHERE	UPPER(p.prod_name) = UPPER('5MP Telephoto Digital Camera') AND
		s.time_id BETWEEN DATE '2001-12-01' AND DATE '2001-12-31'
ORDER BY	s.time_id,
			s.cust_id;