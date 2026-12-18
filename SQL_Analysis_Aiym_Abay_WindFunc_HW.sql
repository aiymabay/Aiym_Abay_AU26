/* window FRAMES (ROWS / RANGE / GROUPS BETWEEN ...) are not used.
	used:
		- ranking functions (ROW_NUMBER, RANK), which do not use frames at all;
		- aggregate window functions with PARTITION BY only and no ORDER BY inside OVER().
		  Without ORDER BY the window always covers the whole partition, so no frame is involved.
*/


/*
	TASK 1
	Top 5 customers by sales in each channel and their share of the channel total.

	how:
		1. customer_channel_sales: total sales for each customer in each channel (GROUP BY).
		2. ranked_customers: two window functions on top of the grouped result:
			- SUM(...) OVER (PARTITION BY channel) gives the channel total on every row.
			  It is calculated BEFORE the top 5 filter, so the percentage uses the sales of
			  ALL customers in the channel, not only the top 5.
			- ROW_NUMBER() OVER (PARTITION BY channel ORDER BY sales DESC) numbers customers
			  inside each channel. ROW_NUMBER is used instead of RANK so that exactly 5 rows
			  come back per channel even when two customers have the same sales; cust_id is
			  the tie-breaker so that the result is the same on every run.
		3. The final SELECT keeps rows with number <= 5 and formats the columns.
		   A window function cannot be used in WHERE of the same query, so the filter goes into
		   the outer query.

	Formatting:
		- the amount is turned into text with TO_CHAR and the mask 'FM999999999990.00', so it
		  always shows exactly two decimals (for example 17338.00, not 17338) in any SQL client.
		- the percentage is turned into text with TO_CHAR (exactly 4 decimals, FM removes the
		  leading spaces) and the % sign is added at the end.
		- ORDER BY uses the original numeric column rc.amount_sold_sum, not the formatted text,
		  so sorting is by value and not alphabetical.
*/
WITH customer_channel_sales AS (
	SELECT	ch.channel_id,
			ch.channel_desc,
			cus.cust_id,
			cus.cust_last_name,
			cus.cust_first_name,
			SUM(sal.amount_sold)	AS amount_sold_sum
	FROM	sh.sales		sal
	INNER JOIN sh.channels	ch	ON sal.channel_id	= ch.channel_id
	INNER JOIN sh.customers	cus	ON sal.cust_id		= cus.cust_id
	GROUP BY ch.channel_id,
			ch.channel_desc,
			cus.cust_id,
			cus.cust_last_name,
			cus.cust_first_name
),
ranked_customers AS (
	SELECT	ccs.channel_desc,
			ccs.cust_id,
			ccs.cust_last_name,
			ccs.cust_first_name,
			ccs.amount_sold_sum,
			SUM(ccs.amount_sold_sum)	OVER (PARTITION BY ccs.channel_id)	AS channel_amount_sold_sum,
			ROW_NUMBER()				OVER (PARTITION BY ccs.channel_id
											  ORDER BY ccs.amount_sold_sum DESC,
													   ccs.cust_id)			AS sales_row_number
	FROM	customer_channel_sales	ccs
)
SELECT	rc.channel_desc,
		rc.cust_last_name,
		rc.cust_first_name,
		TO_CHAR(ROUND(rc.amount_sold_sum, 2), 'FM999999999990.00')										AS amount_sold_sum,
		TO_CHAR(ROUND(rc.amount_sold_sum / rc.channel_amount_sold_sum * 100, 4), 'FM9999990.0000') || ' %'	AS sales_percentage
FROM	ranked_customers	rc
WHERE	rc.sales_row_number <= 5
ORDER BY rc.channel_desc,
		rc.amount_sold_sum DESC;


/*
	TASK 2
	Sales of every product in the Photo category, Asian region, year 2000, by quarter,
	plus the yearly total YEAR_SUM.

	how:
		- crosstab() from the tablefunc extension turns rows into columns:
		  one row per product, one column per quarter (q1..q4).
		- The TWO-argument form crosstab(source_sql, category_sql) is used on purpose.
		  The second query lists all quarters 1..4, so a value always goes into the column
		  of its own quarter. With the one-argument form, if a product had no sales in, for
		  example, Q2, the Q3 value would shift into the q2 column.
		- The source query must be ordered by row name and then by category; crosstab needs
		  this order.
		- Values are cast to TEXT / NUMERIC inside the source query so they exactly match
		  the column types declared in AS ct(...). Otherwise crosstab raises an error.
		- Dollar quoting ($$ ... $$) is used so that 'Photo' and 'Asia' do not need escaped quotes.
		- A quarter with no sales comes out of crosstab as NULL. COALESCE turns it into 0, so it
		  shows 0.00 and year_sum is still correct (NULL + number = NULL).
		- year_sum = sum of the four quarters.
		- All amounts are formatted with TO_CHAR(..., 'FM999999999990.00') so they always show
		  exactly two decimals. Because the formatted columns are text, ORDER BY uses the
		  numeric sum of the quarters, not the year_sum text column; sorting text would compare
		  character by character ("9.00" > "100.00").
		- Region comes from the customer's country (sales -> customers -> countries).
*/
CREATE EXTENSION IF NOT EXISTS tablefunc SCHEMA public;

SELECT	ct.prod_name,
		TO_CHAR(ROUND(COALESCE(ct.q1, 0), 2), 'FM999999999990.00')	AS q1,
		TO_CHAR(ROUND(COALESCE(ct.q2, 0), 2), 'FM999999999990.00')	AS q2,
		TO_CHAR(ROUND(COALESCE(ct.q3, 0), 2), 'FM999999999990.00')	AS q3,
		TO_CHAR(ROUND(COALESCE(ct.q4, 0), 2), 'FM999999999990.00')	AS q4,
		TO_CHAR(ROUND(COALESCE(ct.q1, 0) +
					  COALESCE(ct.q2, 0) +
					  COALESCE(ct.q3, 0) +
					  COALESCE(ct.q4, 0), 2), 'FM999999999990.00')	AS year_sum
FROM	public.crosstab(
			$$
			SELECT	prd.prod_name::TEXT				AS prod_name,
					tim.calendar_quarter_number		AS calendar_quarter_number,
					SUM(sal.amount_sold)::NUMERIC	AS amount_sold_sum
			FROM	sh.sales		sal
			INNER JOIN sh.products	prd	ON sal.prod_id		= prd.prod_id
			INNER JOIN sh.times		tim	ON sal.time_id		= tim.time_id
			INNER JOIN sh.customers	cus	ON sal.cust_id		= cus.cust_id
			INNER JOIN sh.countries	cnt	ON cus.country_id	= cnt.country_id
			WHERE	prd.prod_category	= 'Photo'	AND
					cnt.country_region	= 'Asia'	AND
					tim.calendar_year	= 2000
			GROUP BY prd.prod_name,
					tim.calendar_quarter_number
			ORDER BY prod_name,
					calendar_quarter_number
			$$,
			$$
			SELECT quarter_number FROM generate_series(1, 4) AS quarter_number
			$$
		) AS ct (
			prod_name	TEXT,
			q1			NUMERIC,
			q2			NUMERIC,
			q3			NUMERIC,
			q4			NUMERIC
		)
ORDER BY COALESCE(ct.q1, 0) +
		COALESCE(ct.q2, 0) +
		COALESCE(ct.q3, 0) +
		COALESCE(ct.q4, 0) DESC;


/*
	TASK 3
	Customers who were in the top 300 by sales in EACH of the years 1998, 1999 and 2001,
	calculated separately for every sales channel.

	how:
		1. yearly_channel_sales: sales of each customer per channel per year, only for the
		   three needed years (the year filter is applied before grouping, so 2000 is never read).
		2. ranked_sales: RANK() OVER (PARTITION BY channel, year ORDER BY sales DESC).
		   The partition includes the channel, so each channel has its own ranking and only
		   purchases made in that channel count ("separate calculations for each channel").
		   RANK is chosen instead of ROW_NUMBER so that customers tied at place 300 are treated
		   the same way and none of them is dropped randomly.
		3. top_customers: keep rank <= 300, then GROUP BY channel + customer and
		   HAVING COUNT(DISTINCT calendar_year) = 3, so the customer must be in the top 300 in
		   all three years, not just in one of them. The amount is the sum of those three years
		   in that channel only.
		4. The final SELECT adds the channel and customer names and formats the amount with
		   TO_CHAR(..., 'FM999999999990.00') so it always shows exactly two decimals.
		   ORDER BY uses the numeric tc.amount_sold_sum, not the formatted text.
*/
WITH yearly_channel_sales AS (
	SELECT	sal.channel_id,
			sal.cust_id,
			tim.calendar_year,
			SUM(sal.amount_sold)	AS amount_sold_sum
	FROM	sh.sales	sal
	INNER JOIN sh.times	tim	ON sal.time_id = tim.time_id
	WHERE	tim.calendar_year IN (1998, 1999, 2001)
	GROUP BY sal.channel_id,
			sal.cust_id,
			tim.calendar_year
),
ranked_sales AS (
	SELECT	ycs.channel_id,
			ycs.cust_id,
			ycs.calendar_year,
			ycs.amount_sold_sum,
			RANK() OVER (PARTITION BY ycs.channel_id,
									  ycs.calendar_year
						 ORDER BY ycs.amount_sold_sum DESC)	AS sales_rank
	FROM	yearly_channel_sales	ycs
),
top_customers AS (
	SELECT	rs.channel_id,
			rs.cust_id,
			SUM(rs.amount_sold_sum)	AS amount_sold_sum
	FROM	ranked_sales	rs
	WHERE	rs.sales_rank <= 300
	GROUP BY rs.channel_id,
			rs.cust_id
	HAVING	COUNT(DISTINCT rs.calendar_year) = 3
)
SELECT	ch.channel_desc,
		cus.cust_id,
		cus.cust_last_name,
		cus.cust_first_name,
		TO_CHAR(ROUND(tc.amount_sold_sum, 2), 'FM999999999990.00')	AS amount_sold_sum
FROM	top_customers		tc
INNER JOIN sh.channels	ch	ON tc.channel_id	= ch.channel_id
INNER JOIN sh.customers	cus	ON tc.cust_id		= cus.cust_id
ORDER BY ch.channel_desc,
		tc.amount_sold_sum DESC;


/*
	TASK 4
	Sales for January, February and March 2000 in the Europe and Americas regions,
	by month and product category, with one column per region.

	how:
		- The result needs one row per (month, category) and one column per region.
		  With only two known regions, conditional aggregation with the FILTER clause is the
		  simplest way to pivot: one GROUP BY, one pass over the data, no extension needed.
		  A window function would return one row per sale and then need DISTINCT to collapse
		  the rows, which is more work for the same result, so a plain GROUP BY is used here.
		- The WHERE clause already limits regions to Europe and Americas and months to 1..3
		  of 2000, so only the needed rows are grouped.
		- COALESCE shows 0.00 instead of NULL when a category had no sales in a region that month.
		- TO_CHAR(..., 'FM999999999990.00') always shows exactly two decimals.
		- Sorted by month first and then by category name alphabetically, as required.
*/
SELECT	tim.calendar_month_desc,
		prd.prod_category,
		TO_CHAR(ROUND(COALESCE(SUM(sal.amount_sold) FILTER (WHERE cnt.country_region = 'Americas'), 0), 2), 'FM999999999990.00')	AS americas_sales_sum,
		TO_CHAR(ROUND(COALESCE(SUM(sal.amount_sold) FILTER (WHERE cnt.country_region = 'Europe'), 0), 2), 'FM999999999990.00')		AS europe_sales_sum
FROM	sh.sales		sal
INNER JOIN sh.times		tim	ON sal.time_id		= tim.time_id
INNER JOIN sh.products	prd	ON sal.prod_id		= prd.prod_id
INNER JOIN sh.customers	cus	ON sal.cust_id		= cus.cust_id
INNER JOIN sh.countries	cnt	ON cus.country_id	= cnt.country_id
WHERE	tim.calendar_year			= 2000					AND
		tim.calendar_month_number	IN (1, 2, 3)			AND
		cnt.country_region			IN ('Europe', 'Americas')
GROUP BY tim.calendar_month_desc,
		prd.prod_category
ORDER BY tim.calendar_month_desc,
		prd.prod_category;