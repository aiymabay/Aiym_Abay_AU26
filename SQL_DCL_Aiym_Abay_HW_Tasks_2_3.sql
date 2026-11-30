/*
	SQL_DCL_HW  -  Tasks 2 and 3
	- Every "denied" check is wrapped in a DO block that catches the error and prints it
	  with RAISE NOTICE, so the script runs top-to-bottom without stopping.
	- SET ROLE <role> is used to act as a user without reconnecting. RESET ROLE returns to the admin.
*/


RESET ROLE;

DROP POLICY IF EXISTS pol_rental_client_own_rows	ON public.rental;
DROP POLICY IF EXISTS pol_payment_client_own_rows	ON public.payment;
DROP POLICY IF EXISTS pol_rental_staff_all_rows		ON public.rental;
DROP POLICY IF EXISTS pol_payment_staff_all_rows	ON public.payment;

ALTER TABLE public.rental	DISABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment	DISABLE ROW LEVEL SECURITY;

--remove the test rows inserted by a previous run (marked by a fixed return_date)
DELETE FROM public.rental
WHERE	return_date = TIMESTAMPTZ '2000-01-01 00:00:00+00';

DO $$
DECLARE
	v_role_name TEXT;
BEGIN
	FOREACH v_role_name IN ARRAY ARRAY['rentaluser', 'client_mary_smith', 'client_linda_williams', 'rental', 'client']
	LOOP
		IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname = v_role_name) THEN
			EXECUTE format('DROP OWNED BY %I', v_role_name);	--revokes all its privileges in this DB
			EXECUTE format('DROP ROLE %I', v_role_name);
		END IF;
	END LOOP;
END $$;

DROP FUNCTION IF EXISTS public.fn_get_customer_id_by_role(TEXT);


/*
	TASK 2.1  Create user "rentaluser" (password "rentalpassword").
	          It can connect to the database, nothing else.
*/
CREATE ROLE rentaluser WITH LOGIN PASSWORD 'rentalpassword';

GRANT CONNECT ON DATABASE dvdrental TO rentaluser;

--USAGE on the schema only lets the user "see" objects in it; it gives no access to tables.
GRANT USAGE ON SCHEMA public TO rentaluser;

--check: what rentaluser has right now
SELECT	r.rolname															AS role_name,
		r.rolcanlogin														AS can_login,
		has_database_privilege(r.rolname, 'dvdrental', 'CONNECT')			AS can_connect,
		has_table_privilege(r.rolname, 'public.customer', 'SELECT')			AS can_select_customer
FROM	pg_catalog.pg_roles r
WHERE	r.rolname = 'rentaluser';
/*	 role_name  | can_login | can_connect | can_select_customer
	------------+-----------+-------------+---------------------
	 rentaluser | t         | t           | f						*/

--DENIED: rentaluser cannot read customer yet
SET ROLE rentaluser;
DO $$
BEGIN
	PERFORM c.customer_id FROM public.customer c WHERE c.customer_id = 1;
	RAISE NOTICE 'Task 2.1 UNEXPECTED: select on customer worked';
EXCEPTION WHEN insufficient_privilege THEN
	RAISE NOTICE 'Task 2.1 DENIED as expected: %', SQLERRM;
END $$;
--NOTICE:  Task 2.1 DENIED as expected: permission denied for table customer
RESET ROLE;


/*
	TASK 2.2  Allow rentaluser to read "customer" and check it.
*/
GRANT SELECT ON TABLE public.customer TO rentaluser;

--SUCCESS: select all customers (no WHERE on purpose-the task asks for all rows)
SET ROLE rentaluser;
SELECT	c.customer_id,
		c.first_name,
		c.last_name,
		c.email,
		c.store_id,
		c.active
FROM	public.customer c
ORDER BY c.customer_id;
--result: 599 rows - all customers are returned, no permission error

--DENIED: SELECT on customer does not give access to other tables
DO $$
BEGIN
	PERFORM p.payment_id FROM public.payment p WHERE p.customer_id = 1;
	RAISE NOTICE 'Task 2.2 UNEXPECTED: select on payment worked';
EXCEPTION WHEN insufficient_privilege THEN
	RAISE NOTICE 'Task 2.2 DENIED as expected: %', SQLERRM;
END $$;
--NOTICE:  Task 2.2 DENIED as expected: permission denied for table payment
RESET ROLE;


/*
	TASK 2.3  Create group "rental" and add rentaluser to it.
	          A group is just a role without LOGIN; members inherit its privileges.
*/
CREATE ROLE rental WITH NOLOGIN;

GRANT rental TO rentaluser;

--check membership
SELECT	grp.rolname		AS group_name,
		mbr.rolname		AS member_name
FROM	pg_catalog.pg_auth_members am
INNER JOIN pg_catalog.pg_roles grp ON am.roleid = grp.oid
INNER JOIN pg_catalog.pg_roles mbr ON am.member = mbr.oid
WHERE	grp.rolname = 'rental';
/*	 group_name | member_name
	------------+-------------
	 rental     | rentaluser		*/


/*
	TASK 2.4  Give group "rental" INSERT and UPDATE on "rental".
	          Insert one row and update one row as rentaluser.
*/
GRANT INSERT, UPDATE ON TABLE public.rental TO rental;

/*	Two extra, minimal grants are needed in practice:
	1) rental_id is filled by a sequence (DEFAULT nextval(...)), so INSERT also needs USAGE on that sequence, otherwise: "permission denied for sequence rental_rental_id_seq".
	2) UPDATE ... WHERE rental_id = X has to READ rental_id to find the row, so PostgreSQL requires SELECT on the columns used in WHERE. 
	
	Without it:
	   "permission denied for table rental".
	  I grant SELECT only on the rental_id column (column-level privilege), not the whole table.
	First, the UPDATE is shown failing without the column grant: */

SET ROLE rentaluser;
DO $$
BEGIN
	UPDATE public.rental
	SET		return_date = return_date
	WHERE	rental_id = 1;
	RAISE NOTICE 'Task 2.4 UNEXPECTED: update with WHERE worked without SELECT';
EXCEPTION WHEN insufficient_privilege THEN
	RAISE NOTICE 'Task 2.4 DENIED (no SELECT on rental_id yet): %', SQLERRM;
END $$;
--NOTICE:  Task 2.4 DENIED (no SELECT on rental_id yet): permission denied for table rental
RESET ROLE;

GRANT USAGE ON SEQUENCE public.rental_rental_id_seq TO rental;
GRANT SELECT (rental_id) ON TABLE public.rental TO rental;

--sUCCESS: INSERT a new row as rentaluser
--(return_date 2000-01-01 is a marker so the clean-up section can find test rows)
SET ROLE rentaluser;
INSERT INTO public.rental (rental_date, inventory_id, customer_id, return_date, staff_id)
VALUES	(NOW(), 1, 1, TIMESTAMPTZ '2000-01-01 00:00:00+00', 1);
--INSERT 0 1

--SUCCESS: UPDATE one existing row as rentaluser
UPDATE public.rental
SET		return_date = TIMESTAMPTZ '2005-05-27 21:53:30+00'
WHERE	rental_id = 1;
--UPDATE 1

--DENIED: rentaluser can update but still cannot read the whole row
DO $$
BEGIN
	PERFORM r.rental_date FROM public.rental r WHERE r.rental_id = 1;
	RAISE NOTICE 'Task 2.4 UNEXPECTED: read rental_date worked';
EXCEPTION WHEN insufficient_privilege THEN
	RAISE NOTICE 'Task 2.4 DENIED as expected (only rental_id is readable): %', SQLERRM;
END $$;
--NOTICE:  Task 2.4 DENIED as expected (only rental_id is readable): permission denied for table rental
RESET ROLE;

--verify both changes as admin
SELECT	r.rental_id,
		r.rental_date,
		r.inventory_id,
		r.customer_id,
		r.return_date,
		r.staff_id
FROM	public.rental r
WHERE	r.rental_id = 1 OR
		r.return_date = TIMESTAMPTZ '2000-01-01 00:00:00+00'
ORDER BY r.rental_id;
/*	 rental_id |          rental_date          | inventory_id | customer_id |      return_date       | staff_id
	-----------+-------------------------------+--------------+-------------+------------------------+----------
	         1 | (rental_date)                 |    (...)     |    (...)    | 2005-05-27 21:53:30+00 |  (...)
	   (new id)| (current timestamp)           |            1 |           1 | 2000-01-01 00:00:00+00 |        1
	(row 1 has the updated return_date, the new row is the one inserted by rentaluser)	*/


/* ============================================================================
	TASK 2.5  Revoke INSERT on "rental" from group "rental" and check it is denied.
   ============================================================================ */
REVOKE INSERT ON TABLE public.rental FROM rental;

SET ROLE rentaluser;

--DENIED: insert
DO $$
BEGIN
	INSERT INTO public.rental (rental_date, inventory_id, customer_id, return_date, staff_id)
	VALUES	(NOW(), 2, 1, TIMESTAMPTZ '2000-01-01 00:00:00+00', 1);
	RAISE NOTICE 'Task 2.5 UNEXPECTED: insert worked';
EXCEPTION WHEN insufficient_privilege THEN
	RAISE NOTICE 'Task 2.5 DENIED as expected: %', SQLERRM;
END $$;
--NOTICE:  Task 2.5 DENIED as expected: permission denied for table rental

--SUCCESS: UPDATE was not revoked, so it still works
UPDATE public.rental
SET		return_date = TIMESTAMPTZ '2005-05-27 21:53:30+00'
WHERE	rental_id = 1;
--UPDATE 1
RESET ROLE;

SELECT	has_table_privilege('rentaluser', 'public.rental', 'INSERT')	AS can_insert,
		has_table_privilege('rentaluser', 'public.rental', 'UPDATE')	AS can_update;
/*	 can_insert | can_update
	------------+------------
	 f          | t			*/


/*
	TASK 2.6  Personal role for an existing customer: client_{first_name}_{last_name}.
	          Customer LINDA WILLIAMS (customer_id = 3) -> role client_linda_williams.
	          (customer 1 was renamed in an earlier homework, so I took customer 3)
  */

--check that the customer's payment and rental history is not empty
SELECT	c.customer_id,
		c.first_name,
		c.last_name,
		(SELECT COUNT(*) FROM public.rental r  WHERE r.customer_id = c.customer_id)	AS rental_count,
		(SELECT COUNT(*) FROM public.payment p WHERE p.customer_id = c.customer_id)	AS payment_count
FROM	public.customer c
WHERE	UPPER(TRIM(c.first_name)) = 'LINDA' AND
		UPPER(TRIM(c.last_name))  = 'WILLIAMS';
/*	 customer_id | first_name | last_name | rental_count | payment_count
	-------------+------------+-----------+--------------+---------------
	           3 | LINDA      | WILLIAMS  |           52 |            52	*/

--role names are written in lower case (unquoted identifiers are folded to lower case anyway)
CREATE ROLE client_linda_williams WITH LOGIN PASSWORD 'client_linda_williams_pwd';

GRANT CONNECT ON DATABASE dvdrental TO client_linda_williams;
GRANT USAGE ON SCHEMA public TO client_linda_williams;

--DENIED: the new client role has no table privileges yet
SET ROLE client_linda_williams;
DO $$
BEGIN
	PERFORM r.rental_id FROM public.rental r WHERE r.customer_id = 3;
	RAISE NOTICE 'Task 2.6 UNEXPECTED: select on rental worked';
EXCEPTION WHEN insufficient_privilege THEN
	RAISE NOTICE 'Task 2.6 DENIED as expected: %', SQLERRM;
END $$;
--NOTICE:  Task 2.6 DENIED as expected: permission denied for table rental
RESET ROLE;


/*
	TASK 3  Row-level security: the client sees only their own rows
	        in "rental" and "payment".

	Design:
	- Group role "client" holds the privileges; every client_<first>_<last> role is a member.
	  Adding a new customer later = CREATE ROLE + GRANT client. No new policies needed.
	
	- Function fn_get_customer_id_by_role(role_name) maps a role name to its customer_id.
	  It is SECURITY DEFINER, so the client does NOT need SELECT on the whole customer table
	  (otherwise they could read every customer's e-mail).
	
	- Policies compare customer_id with fn_get_customer_id_by_role(current_user).
	  current_user is evaluated by the caller (the client), and passed in as an argument.
	
	- When RLS is enabled, all non-owner roles get "default deny". Group "rental" (staff,
	  Task 2) still needs to work with the table, so it gets an "all rows" policy.
*/

CREATE ROLE client WITH NOLOGIN;
GRANT client TO client_linda_williams;

CREATE OR REPLACE FUNCTION public.fn_get_customer_id_by_role(p_role_name TEXT)
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
	SELECT	c.customer_id
	FROM	public.customer c
	WHERE	'client_' || LOWER(TRIM(c.first_name)) || '_' || LOWER(TRIM(c.last_name)) = p_role_name
	LIMIT 1;
$$;

--only clients may call the function (PUBLIC gets EXECUTE on new functions by default)
REVOKE EXECUTE ON FUNCTION public.fn_get_customer_id_by_role(TEXT) FROM PUBLIC;
GRANT  EXECUTE ON FUNCTION public.fn_get_customer_id_by_role(TEXT) TO client;

--table privileges for clients: read-only
GRANT SELECT ON TABLE public.rental  TO client;
GRANT SELECT ON TABLE public.payment TO client;

--turn RLS on
ALTER TABLE public.rental  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment ENABLE ROW LEVEL SECURITY;

--client policies: only own rows
CREATE POLICY pol_rental_client_own_rows ON public.rental
	FOR SELECT
	TO client
	USING (customer_id = public.fn_get_customer_id_by_role(current_user));

CREATE POLICY pol_payment_client_own_rows ON public.payment
	FOR SELECT
	TO client
	USING (customer_id = public.fn_get_customer_id_by_role(current_user));

--staff policies: keep Task 2 working for group "rental" after RLS is on
CREATE POLICY pol_rental_staff_all_rows ON public.rental
	FOR ALL
	TO rental
	USING (TRUE)
	WITH CHECK (TRUE);

--show the policies
SELECT	pol.tablename,
		pol.policyname,
		pol.roles,
		pol.cmd,
		pol.qual
FROM	pg_catalog.pg_policies pol
WHERE	pol.schemaname = 'public'
ORDER BY pol.tablename, pol.policyname;


/*checks: ALLOWED records*/
SET ROLE client_linda_williams;

-- rentals: only customer_id = 3 is returned, without any WHERE on customer_id
SELECT	r.customer_id,
		COUNT(*)					AS rental_count,
		MIN(r.rental_date)			AS first_rental_date,
		MAX(r.rental_date)			AS last_rental_date
FROM	public.rental r
GROUP BY r.customer_id;
/*	 customer_id | rental_count |   first_rental_date    |       last_rental_date
	-------------+--------------+------------------------+-------------------------------
	           3 |           52 | 2005-05-27 20:17:09 +0600 | 2005-08-23 10:10:14 +0600	*/

--payments: only customer_id = 3
SELECT	p.customer_id,
		COUNT(*)					AS payment_count,
		SUM(p.amount)				AS payment_amount_sum
FROM	public.payment p
GROUP BY p.customer_id;
/*	 customer_id | payment_count | payment_amount_sum
	-------------+---------------+--------------------
	           3 |            52 |             365.56	*/

--few of the client's own rows
SELECT	p.payment_id,
		p.rental_id,
		p.amount,
		p.payment_date
FROM	public.payment p
WHERE	p.customer_id = 3
ORDER BY p.payment_date
LIMIT 5;
/*	 payment_id | rental_id | amount |        payment_date
	------------+-----------+--------+-----------------------------
	      16680 |       435 |   1.99 | 2017-01-27 18:45:35.996 +0600
	      16681 |       830 |   2.99 | 2017-01-30 00:12:21.996 +0600
	      18503 |      1546 |   8.99 | 2017-02-16 03:02:31.996 +0600
	      18504 |      1726 |   6.99 | 2017-02-16 16:47:36.996 +0600
	      18505 |      1911 |   6.99 | 2017-02-17 06:43:41.996 +0600	*/


/* check DENIED other customers' records*/

-- another customer's rentals: 0 rows (RLS filters them out silently, no error)
SELECT	r.rental_id,
		r.customer_id,
		r.rental_date
FROM	public.rental r
WHERE	r.customer_id = 2;
/*	 rental_id | customer_id | rental_date
	-----------+-------------+-------------
	(0 rows)										*/

--another customer's payments: 0 rows
SELECT	p.payment_id,
		p.customer_id,
		p.amount
FROM	public.payment p
WHERE	p.customer_id = 2;
/*	(0 rows)	*/

--the client cannot change data: no UPDATE privilege -> error
DO $$
BEGIN
	UPDATE public.payment
	SET		amount = 0
	WHERE	customer_id = 3;
	RAISE NOTICE 'Task 3 UNEXPECTED: update on payment worked';
EXCEPTION WHEN insufficient_privilege THEN
	RAISE NOTICE 'Task 3 DENIED as expected: %', SQLERRM;
END $$;
--NOTICE:  Task 3 DENIED as expected: permission denied for table payment

--the client cannot read the customer table (so other customers' personal data is hidden) -> error
DO $$
BEGIN
	PERFORM c.email FROM public.customer c WHERE c.customer_id = 2;
	RAISE NOTICE 'Task 3 UNEXPECTED: select on customer worked';
EXCEPTION WHEN insufficient_privilege THEN
	RAISE NOTICE 'Task 3 DENIED as expected: %', SQLERRM;
END $$;
--NOTICE:  Task 3 DENIED as expected: permission denied for table customer
RESET ROLE;


/* checks: other roles */

--admin / table owner is not limited by RLS (no FORCE ROW LEVEL SECURITY): sees all customers
--(no WHERE on purpose - we count over the whole table)
SELECT	COUNT(DISTINCT r.customer_id)	AS customer_count
FROM	public.rental r;
/*	 customer_count
	----------------
	            599		*/

--staff (rentaluser via group "rental") can still update any rental thanks to the staff policy
SET ROLE rentaluser;
UPDATE public.rental
SET		return_date = TIMESTAMPTZ '2005-05-27 21:53:30+00'
WHERE	rental_id = 1;
-- UPDATE 1



RESET ROLE;