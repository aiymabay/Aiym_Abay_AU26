-- SQL_DCL_HW - Tasks 2 and 3

-- How to run: connect as postgres (superuser, owner of the tables) and run the
-- whole script top to bottom (DBeaver: Execute SQL Script, Alt+X).
-- The script can be run again any number of times.
--
-- Notes:
-- - No customer, rental, inventory or staff IDs and no client role name are
--   written in the code. Section 0 picks them from the data and stores them in
--   session settings (dcl.*). Later statements read them with
--   current_setting('dcl.<name>').
-- - Every "denied" check is a DO block that catches the error and prints it
--   with RAISE NOTICE, so the script does not stop on expected errors.
-- - SET ROLE is used to act as another role without reconnecting, RESET ROLE
--   goes back to postgres. The personal client role name is known only at run
--   time, so for it SET ROLE is run with EXECUTE format('SET ROLE %I', ...)
--   inside a DO block.
-- - Section 4 deletes the inserted test row and restores the updated row, so
--   the table data is the same after the run as before it. Roles, grants and
--   RLS policies stay, because they are the result of the homework.


-- SECTION 0. Clean up a previous run and pick the test data

RESET ROLE;

DROP POLICY IF EXISTS pol_rental_client_own_rows  ON public.rental;
DROP POLICY IF EXISTS pol_payment_client_own_rows ON public.payment;
DROP POLICY IF EXISTS pol_rental_staff_all_rows   ON public.rental;

ALTER TABLE public.rental  DISABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment DISABLE ROW LEVEL SECURITY;

-- Drop the roles of a previous run: the personal client_* roles (members of
-- group "client") first, then rentaluser and the groups.
-- DROP OWNED BY revokes all privileges of the role in this database.
DO $$
DECLARE
    v_role_names    TEXT[];
    v_role_name     TEXT;
BEGIN
    SELECT  ARRAY_AGG(mbr.rolname)
    INTO    v_role_names
    FROM    pg_catalog.pg_auth_members am
    INNER JOIN pg_catalog.pg_roles grp ON am.roleid = grp.oid
    INNER JOIN pg_catalog.pg_roles mbr ON am.member = mbr.oid
    WHERE   grp.rolname = 'client';

    v_role_names := COALESCE(v_role_names, ARRAY[]::TEXT[]) || ARRAY['rentaluser', 'rental', 'client'];

    FOREACH v_role_name IN ARRAY v_role_names
    LOOP
        IF EXISTS (SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname = v_role_name) THEN
            EXECUTE format('DROP OWNED BY %I', v_role_name);
            EXECUTE format('DROP ROLE %I', v_role_name);
        END IF;
    END LOOP;
END $$;

DROP FUNCTION IF EXISTS public.fn_get_customer_id_by_role(TEXT);

-- Safety net: rows left by an interrupted earlier run.
-- Test rows are inserted with the marker return_date 2000-01-01.
DELETE FROM public.rental
WHERE   return_date = TIMESTAMPTZ '2000-01-01 00:00:00+00';

-- Pick the test data and keep it in session settings.
DO $$
DECLARE
    v_customer_id           INTEGER;
    v_role_name             TEXT;
    v_other_customer_id     INTEGER;
    v_update_rental_id      INTEGER;
    v_inventory_id          INTEGER;
    v_staff_id              INTEGER;
BEGIN
    -- The client: the first customer (by id) whose rental and payment history
    -- is not empty. A customer whose first and last name are shared with another
    -- customer is skipped, because the role name must point to exactly one customer.
    SELECT  c.customer_id,
            format('client_%s_%s', LOWER(TRIM(c.first_name)), LOWER(TRIM(c.last_name)))
    INTO    v_customer_id,
            v_role_name
    FROM    public.customer c
    WHERE   EXISTS (SELECT 1 FROM public.rental r  WHERE r.customer_id = c.customer_id) AND
            EXISTS (SELECT 1 FROM public.payment p WHERE p.customer_id = c.customer_id) AND
            NOT EXISTS (SELECT  1
                        FROM    public.customer c2
                        WHERE   c2.customer_id <> c.customer_id AND
                                LOWER(TRIM(c2.first_name)) = LOWER(TRIM(c.first_name)) AND
                                LOWER(TRIM(c2.last_name))  = LOWER(TRIM(c.last_name)))
    ORDER BY c.customer_id
    LIMIT 1;

    IF v_customer_id IS NULL THEN
        RAISE EXCEPTION 'No customer with rental and payment history was found';
    END IF;

    -- Another customer with rentals: used for the "other customer's records"
    -- checks and as the customer of the test row.
    SELECT  MIN(r.customer_id)
    INTO    v_other_customer_id
    FROM    public.rental r
    WHERE   r.customer_id <> v_customer_id;

    -- An existing rental of that customer: updated in Task 2.4, restored in Section 4.
    SELECT  MIN(r.rental_id)
    INTO    v_update_rental_id
    FROM    public.rental r
    WHERE   r.customer_id = v_other_customer_id;

    SELECT MIN(i.inventory_id) INTO v_inventory_id FROM public.inventory i;
    SELECT MIN(s.staff_id)     INTO v_staff_id     FROM public.staff s;

    PERFORM set_config('dcl.client_customer_id', v_customer_id::TEXT,       FALSE);
    PERFORM set_config('dcl.client_role',        v_role_name,               FALSE);
    PERFORM set_config('dcl.other_customer_id',  v_other_customer_id::TEXT, FALSE);
    PERFORM set_config('dcl.update_rental_id',   v_update_rental_id::TEXT,  FALSE);
    PERFORM set_config('dcl.inventory_id',       v_inventory_id::TEXT,      FALSE);
    PERFORM set_config('dcl.staff_id',           v_staff_id::TEXT,          FALSE);
    PERFORM set_config('dcl.test_rental_id',     '',                        FALSE);  -- filled in Task 2.4

    -- expected row counts for the RLS checks in Task 3
    PERFORM set_config('dcl.client_rental_count',
                       (SELECT COUNT(*) FROM public.rental r  WHERE r.customer_id = v_customer_id)::TEXT, FALSE);
    PERFORM set_config('dcl.client_payment_count',
                       (SELECT COUNT(*) FROM public.payment p WHERE p.customer_id = v_customer_id)::TEXT, FALSE);

    RAISE NOTICE 'Picked: client customer_id = %, client role = %, other customer_id = %, rental_id to update = %, inventory_id = %, staff_id = %',
                 v_customer_id, v_role_name, v_other_customer_id, v_update_rental_id, v_inventory_id, v_staff_id;
END $$;

-- Keep the original values of the row that Task 2.4 updates.
-- Section 4 puts them back.
DROP TABLE IF EXISTS pg_temp.dcl_rental_backup;

CREATE TEMP TABLE dcl_rental_backup AS
SELECT  r.rental_id,
        r.return_date,
        r.last_update
FROM    public.rental r
WHERE   r.rental_id = current_setting('dcl.update_rental_id')::INTEGER;

-- show the picked values
SELECT  current_setting('dcl.client_customer_id')   AS client_customer_id,
        current_setting('dcl.client_role')          AS client_role,
        current_setting('dcl.other_customer_id')    AS other_customer_id,
        current_setting('dcl.update_rental_id')     AS update_rental_id,
        current_setting('dcl.inventory_id')         AS inventory_id,
        current_setting('dcl.staff_id')             AS staff_id;


-- TASK 2.1 Create user "rentaluser" with password "rentalpassword".
--          It can connect to the database and nothing else.

CREATE ROLE rentaluser WITH LOGIN PASSWORD 'rentalpassword';
GRANT CONNECT ON DATABASE dvdrental TO rentaluser;

-- No GRANT USAGE ON SCHEMA public here: PUBLIC (every role) already has USAGE
-- on schema public (see Task 1, part 2), so an extra grant would be redundant.

-- check: what rentaluser has right now
SELECT  r.rolname                                                       AS role_name,
        r.rolcanlogin                                                   AS can_login,
        has_database_privilege(r.rolname, current_database(), 'CONNECT') AS can_connect,
        has_schema_privilege(r.rolname, 'public', 'USAGE')              AS schema_usage_from_public,
        has_table_privilege(r.rolname, 'public.customer', 'SELECT')     AS can_select_customer
FROM    pg_catalog.pg_roles r
WHERE   r.rolname = 'rentaluser';
-- output:
--  role_name  | can_login | can_connect | schema_usage_from_public | can_select_customer
--  rentaluser | true      | true        | true                     | false

-- DENIED: rentaluser cannot read customer yet
SET ROLE rentaluser;

DO $$
BEGIN
    PERFORM c.customer_id FROM public.customer c LIMIT 1;
    RAISE NOTICE 'Task 2.1 UNEXPECTED: select on customer worked';
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Task 2.1 DENIED as expected: %', SQLERRM;
END $$;
-- NOTICE: Task 2.1 DENIED as expected: permission denied for table customer

RESET ROLE;


-- TASK 2.2 Allow rentaluser to read "customer" and check it.

GRANT SELECT ON TABLE public.customer TO rentaluser;

-- SUCCESS: select all customers (no WHERE on purpose, the task asks for all rows)
SET ROLE rentaluser;

SELECT  c.customer_id,
        c.first_name,
        c.last_name,
        c.email,
        c.store_id,
        c.active
FROM    public.customer c
ORDER BY c.customer_id;
-- output: 599 rows, all customers are returned, no permission error

-- DENIED: SELECT on customer does not give access to other tables
DO $$
BEGIN
    PERFORM p.payment_id FROM public.payment p LIMIT 1;
    RAISE NOTICE 'Task 2.2 UNEXPECTED: select on payment worked';
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Task 2.2 DENIED as expected: %', SQLERRM;
END $$;
-- NOTICE: Task 2.2 DENIED as expected: permission denied for table payment

RESET ROLE;


-- =============================================================================
-- TASK 2.3 Create group "rental" and add rentaluser to it.
--          A group is a role without LOGIN, its members inherit its privileges.
-- =============================================================================

CREATE ROLE rental WITH NOLOGIN;
GRANT rental TO rentaluser;

-- check membership
SELECT  grp.rolname     AS group_name,
        mbr.rolname     AS member_name
FROM    pg_catalog.pg_auth_members am
INNER JOIN pg_catalog.pg_roles grp ON am.roleid = grp.oid
INNER JOIN pg_catalog.pg_roles mbr ON am.member = mbr.oid
WHERE   grp.rolname = 'rental';
-- output:
--  group_name | member_name
--  rental     | rentaluser


-- TASK 2.4 Give group "rental" INSERT and UPDATE on "rental".
--          Insert one row and update one existing row as rentaluser.

GRANT INSERT, UPDATE ON TABLE public.rental TO rental;

-- Two extra, minimal grants are needed in practice:
-- 1) rental_id is filled by a sequence (DEFAULT nextval(...)), so INSERT also
--    needs USAGE on that sequence, otherwise:
--    "permission denied for sequence rental_rental_id_seq".
-- 2) UPDATE ... WHERE rental_id = X has to read rental_id to find the row, so
--    PostgreSQL requires SELECT on the columns used in WHERE, otherwise:
--    "permission denied for table rental".
--    I grant SELECT only on the rental_id column (column-level privilege),
--    not on the whole table.
-- First the UPDATE is shown failing without the column grant:
SET ROLE rentaluser;

DO $$
BEGIN
    UPDATE public.rental
    SET     return_date = NOW()
    WHERE   rental_id = current_setting('dcl.update_rental_id')::INTEGER;
    RAISE NOTICE 'Task 2.4 UNEXPECTED: update with WHERE worked without SELECT';
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Task 2.4 DENIED (no SELECT on rental_id yet): %', SQLERRM;
END $$;
-- NOTICE: Task 2.4 DENIED (no SELECT on rental_id yet): permission denied for table rental

RESET ROLE;

GRANT USAGE ON SEQUENCE public.rental_rental_id_seq TO rental;
GRANT SELECT (rental_id) ON TABLE public.rental TO rental;

-- SUCCESS: INSERT a new row as rentaluser.
-- The new rental_id is kept in dcl.test_rental_id, Section 4 deletes this row.
-- return_date 2000-01-01 marks the row as test data (see Section 0).
SET ROLE rentaluser;

DO $$
DECLARE
    v_rental_id INTEGER;
BEGIN
    INSERT INTO public.rental (rental_date, inventory_id, customer_id, return_date, staff_id)
    VALUES  (NOW(),
             current_setting('dcl.inventory_id')::INTEGER,
             current_setting('dcl.other_customer_id')::INTEGER,
             TIMESTAMPTZ '2000-01-01 00:00:00+00',
             current_setting('dcl.staff_id')::INTEGER)
    RETURNING rental_id INTO v_rental_id;

    PERFORM set_config('dcl.test_rental_id', v_rental_id::TEXT, FALSE);
    RAISE NOTICE 'Task 2.4 SUCCESS: row inserted, rental_id = %', v_rental_id;
END $$;
-- NOTICE: Task 2.4 SUCCESS: row inserted, rental_id = <new id>

-- SUCCESS: UPDATE one existing row as rentaluser (restored in Section 4)
UPDATE public.rental
SET     return_date = NOW()
WHERE   rental_id = current_setting('dcl.update_rental_id')::INTEGER;
-- output: UPDATE 1

-- DENIED: rentaluser can update, but still cannot read the whole row
DO $$
BEGIN
    PERFORM r.rental_date
    FROM    public.rental r
    WHERE   r.rental_id = current_setting('dcl.update_rental_id')::INTEGER;
    RAISE NOTICE 'Task 2.4 UNEXPECTED: read rental_date worked';
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Task 2.4 DENIED as expected (only rental_id is readable): %', SQLERRM;
END $$;
-- NOTICE: Task 2.4 DENIED as expected (only rental_id is readable): permission denied for table rental

RESET ROLE;

-- verify both changes as admin
SELECT  r.rental_id,
        r.rental_date,
        r.inventory_id,
        r.customer_id,
        r.return_date,
        r.staff_id
FROM    public.rental r
WHERE   r.rental_id IN (current_setting('dcl.update_rental_id')::INTEGER,
                        current_setting('dcl.test_rental_id')::INTEGER)
ORDER BY r.rental_id;
-- output: 2 rows
--  - the updated row: return_date = time of the run
--  - the inserted row: return_date = 2000-01-01 (marker), inventory_id, customer_id
--    and staff_id are the values picked in Section 0


-- TASK 2.5 Revoke INSERT on "rental" from group "rental" and check it is denied.

REVOKE INSERT ON TABLE public.rental FROM rental;

SET ROLE rentaluser;

-- DENIED: insert
DO $$
BEGIN
    INSERT INTO public.rental (rental_date, inventory_id, customer_id, return_date, staff_id)
    VALUES  (NOW(),
             current_setting('dcl.inventory_id')::INTEGER,
             current_setting('dcl.other_customer_id')::INTEGER,
             TIMESTAMPTZ '2000-01-01 00:00:00+00',
             current_setting('dcl.staff_id')::INTEGER);
    RAISE NOTICE 'Task 2.5 UNEXPECTED: insert worked';
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Task 2.5 DENIED as expected: %', SQLERRM;
END $$;
-- NOTICE: Task 2.5 DENIED as expected: permission denied for table rental

-- SUCCESS: UPDATE was not revoked, so it still works
UPDATE public.rental
SET     return_date = NOW()
WHERE   rental_id = current_setting('dcl.update_rental_id')::INTEGER;
-- output: UPDATE 1

RESET ROLE;

SELECT  has_table_privilege('rentaluser', 'public.rental', 'INSERT')    AS can_insert,
        has_table_privilege('rentaluser', 'public.rental', 'UPDATE')    AS can_update;
-- output:
--  can_insert | can_update
--  false      | true


-- TASK 2.6 Personal role for an existing customer: client_{first_name}_{last_name}.
--          The customer was picked in Section 0 (rental and payment history
--          not empty), the role name was built with
--          format('client_%s_%s', LOWER(first_name), LOWER(last_name)).

-- check that the customer's rental and payment history is not empty
SELECT  c.customer_id,
        c.first_name,
        c.last_name,
        current_setting('dcl.client_role')                                          AS role_name,
        (SELECT COUNT(*) FROM public.rental r  WHERE r.customer_id = c.customer_id)  AS rental_count,
        (SELECT COUNT(*) FROM public.payment p WHERE p.customer_id = c.customer_id)  AS payment_count
FROM    public.customer c
WHERE   c.customer_id = current_setting('dcl.client_customer_id')::INTEGER;
-- output: 1 row, rental_count > 0 and payment_count > 0

-- create the role if it does not exist yet
DO $$
DECLARE
    v_role_name TEXT := current_setting('dcl.client_role');
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles r WHERE r.rolname = v_role_name) THEN
        EXECUTE format('CREATE ROLE %I WITH LOGIN PASSWORD %L', v_role_name, v_role_name || '_pwd');
        RAISE NOTICE 'Task 2.6 role % created', v_role_name;
    ELSE
        RAISE NOTICE 'Task 2.6 role % already exists', v_role_name;
    END IF;

    EXECUTE format('GRANT CONNECT ON DATABASE %I TO %I', current_database(), v_role_name);
END $$;

-- DENIED: the new client role has no table privileges yet
DO $$
BEGIN
    EXECUTE format('SET ROLE %I', current_setting('dcl.client_role'));
END $$;

DO $$
BEGIN
    PERFORM r.rental_id
    FROM    public.rental r
    WHERE   r.customer_id = current_setting('dcl.client_customer_id')::INTEGER;
    RAISE NOTICE 'Task 2.6 UNEXPECTED: select on rental worked';
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Task 2.6 DENIED as expected (as %): %', current_user, SQLERRM;
END $$;
-- NOTICE: Task 2.6 DENIED as expected (as client_...): permission denied for table rental

RESET ROLE;


-- TASK 3 Row-level security: the client sees only their own rows
--        in "rental" and "payment".
--
-- Design:
-- - Group role "client" holds the privileges, every client_<first>_<last> role
--   is a member. Adding a new customer later = CREATE ROLE + GRANT client.
--   No new policies are needed.
-- - Function fn_get_customer_id_by_role(role_name) maps a role name to its
--   customer_id. It is SECURITY DEFINER, so the client does NOT need SELECT on
--   the whole customer table (otherwise they could read every customer's e-mail).
-- - The policies compare customer_id with fn_get_customer_id_by_role(current_user).
--   current_user is evaluated for the caller (the client) and passed in as an argument.
-- - When RLS is enabled, all non-owner roles get "default deny". Group "rental"
--   (staff, Task 2) still needs to work with the table, so it gets an
--   "all rows" policy on rental.

CREATE ROLE client WITH NOLOGIN;

DO $$
BEGIN
    EXECUTE format('GRANT client TO %I', current_setting('dcl.client_role'));
END $$;

CREATE OR REPLACE FUNCTION public.fn_get_customer_id_by_role(p_role_name TEXT)
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
    SELECT  c.customer_id
    FROM    public.customer c
    WHERE   format('client_%s_%s', LOWER(TRIM(c.first_name)), LOWER(TRIM(c.last_name))) = p_role_name
    LIMIT 1;
$$;

-- only clients may call the function (PUBLIC gets EXECUTE on new functions by default)
REVOKE EXECUTE ON FUNCTION public.fn_get_customer_id_by_role(TEXT) FROM PUBLIC;
GRANT  EXECUTE ON FUNCTION public.fn_get_customer_id_by_role(TEXT) TO client;

-- table privileges for clients: read-only
GRANT SELECT ON TABLE public.rental  TO client;
GRANT SELECT ON TABLE public.payment TO client;

-- turn RLS on
ALTER TABLE public.rental  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment ENABLE ROW LEVEL SECURITY;

-- client policies: only own rows
CREATE POLICY pol_rental_client_own_rows ON public.rental
    FOR SELECT
    TO client
    USING (customer_id = public.fn_get_customer_id_by_role(current_user));

CREATE POLICY pol_payment_client_own_rows ON public.payment
    FOR SELECT
    TO client
    USING (customer_id = public.fn_get_customer_id_by_role(current_user));

-- staff policy: keeps Task 2 working for group "rental" after RLS is on
CREATE POLICY pol_rental_staff_all_rows ON public.rental
    FOR ALL
    TO rental
    USING (TRUE)
    WITH CHECK (TRUE);

-- show the policies
SELECT  pol.tablename,
        pol.policyname,
        pol.roles,
        pol.cmd,
        pol.qual
FROM    pg_catalog.pg_policies pol
WHERE   pol.schemaname = 'public'
ORDER BY pol.tablename, pol.policyname;
-- output: 3 rows
--  payment | pol_payment_client_own_rows | {client} | SELECT | (customer_id = fn_get_customer_id_by_role((CURRENT_USER)::text))
--  rental  | pol_rental_client_own_rows  | {client} | SELECT | (customer_id = fn_get_customer_id_by_role((CURRENT_USER)::text))
--  rental  | pol_rental_staff_all_rows   | {rental} | ALL    | true


-- Checks: ALLOWED records (acting as the client role)

DO $$
BEGIN
    EXECUTE format('SET ROLE %I', current_setting('dcl.client_role'));
END $$;

-- rentals: only the client's customer_id is returned, without any WHERE on customer_id
SELECT  r.customer_id,
        COUNT(*)            AS rental_count,
        MIN(r.rental_date)  AS first_rental_date,
        MAX(r.rental_date)  AS last_rental_date
FROM    public.rental r
GROUP BY r.customer_id;
-- output: exactly 1 row, customer_id = the client's customer_id

-- payments: only the client's customer_id
SELECT  p.customer_id,
        COUNT(*)            AS payment_count,
        SUM(p.amount)       AS payment_amount_sum
FROM    public.payment p
GROUP BY p.customer_id;
-- output: exactly 1 row, customer_id = the client's customer_id

-- a few of the client's own rows
SELECT  p.payment_id,
        p.rental_id,
        p.amount,
        p.payment_date
FROM    public.payment p
WHERE   p.customer_id = current_setting('dcl.client_customer_id')::INTEGER
ORDER BY p.payment_date
LIMIT 5;
-- output: 5 rows of the client's own payments

-- self-check: compare what the client sees with the counts postgres saw in Section 0
DO $$
DECLARE
    v_client_id             INTEGER := current_setting('dcl.client_customer_id')::INTEGER;
    v_rental_rows           BIGINT;
    v_rental_other_rows     BIGINT;
    v_payment_rows          BIGINT;
    v_payment_other_rows    BIGINT;
BEGIN
    SELECT  COUNT(*),
            COUNT(*) FILTER (WHERE r.customer_id <> v_client_id)
    INTO    v_rental_rows, v_rental_other_rows
    FROM    public.rental r;

    SELECT  COUNT(*),
            COUNT(*) FILTER (WHERE p.customer_id <> v_client_id)
    INTO    v_payment_rows, v_payment_other_rows
    FROM    public.payment p;

    RAISE NOTICE 'Task 3 as %: rental rows visible = % (expected %), rows of other customers = %',
                 current_user, v_rental_rows, current_setting('dcl.client_rental_count'), v_rental_other_rows;
    RAISE NOTICE 'Task 3 as %: payment rows visible = % (expected %), rows of other customers = %',
                 current_user, v_payment_rows, current_setting('dcl.client_payment_count'), v_payment_other_rows;
END $$;
-- NOTICE: rows visible = expected count, rows of other customers = 0 (for both tables)


-- Checks: DENIED access to other customers' records

-- another customer's rentals: 0 rows (RLS filters them out silently, no error)
SELECT  r.rental_id,
        r.customer_id,
        r.rental_date
FROM    public.rental r
WHERE   r.customer_id = current_setting('dcl.other_customer_id')::INTEGER;
-- output: 0 rows

-- another customer's payments: 0 rows
SELECT  p.payment_id,
        p.customer_id,
        p.amount
FROM    public.payment p
WHERE   p.customer_id = current_setting('dcl.other_customer_id')::INTEGER;
-- output: 0 rows

-- the client cannot change data: no UPDATE privilege -> error
DO $$
BEGIN
    UPDATE public.payment
    SET     amount = 0
    WHERE   customer_id = current_setting('dcl.client_customer_id')::INTEGER;
    RAISE NOTICE 'Task 3 UNEXPECTED: update on payment worked';
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Task 3 DENIED as expected: %', SQLERRM;
END $$;
-- NOTICE: Task 3 DENIED as expected: permission denied for table payment

-- the client cannot read the customer table (other customers' personal data is hidden) -> error
DO $$
BEGIN
    PERFORM c.email
    FROM    public.customer c
    WHERE   c.customer_id = current_setting('dcl.other_customer_id')::INTEGER;
    RAISE NOTICE 'Task 3 UNEXPECTED: select on customer worked';
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Task 3 DENIED as expected: %', SQLERRM;
END $$;
-- NOTICE: Task 3 DENIED as expected: permission denied for table customer

RESET ROLE;


-- Checks: other roles

-- admin / table owner is not limited by RLS (no FORCE ROW LEVEL SECURITY):
-- sees the rentals of all customers (no WHERE on purpose, counts over the whole table)
SELECT  COUNT(DISTINCT r.customer_id)   AS customer_count
FROM    public.rental r;
-- output: 599

-- staff (rentaluser via group "rental") can still update any rental thanks to
-- the staff policy (restored in Section 4)
SET ROLE rentaluser;

UPDATE public.rental
SET     return_date = NOW()
WHERE   rental_id = current_setting('dcl.update_rental_id')::INTEGER;
-- output: UPDATE 1

RESET ROLE;


-- SECTION 4. Undo the test data changes
-- Deletes the row inserted in Task 2.4 and restores return_date and
-- last_update of the updated row. Triggers are switched off only for this
-- transaction (session_replication_role = replica), otherwise the
-- last_update trigger would overwrite the restored last_update.
-- The rental_id sequence is moved back if nothing else used it after the test.

RESET ROLE;

DO $$
DECLARE
    v_test_rental_id    INTEGER := NULLIF(current_setting('dcl.test_rental_id', TRUE), '')::INTEGER;
    v_deleted_count     INTEGER;
BEGIN
    PERFORM set_config('session_replication_role', 'replica', TRUE);

    UPDATE public.rental r
    SET     return_date = b.return_date,
            last_update = b.last_update
    FROM    dcl_rental_backup b
    WHERE   r.rental_id = b.rental_id;

    DELETE FROM public.rental
    WHERE   rental_id = v_test_rental_id OR
            return_date = TIMESTAMPTZ '2000-01-01 00:00:00+00';
    GET DIAGNOSTICS v_deleted_count = ROW_COUNT;

    IF v_test_rental_id IS NOT NULL AND
       v_test_rental_id = (SELECT s.last_value FROM public.rental_rental_id_seq s) THEN
        PERFORM setval('public.rental_rental_id_seq', v_test_rental_id - 1);
    END IF;

    RAISE NOTICE 'Clean-up: updated row restored, % test row(s) deleted', v_deleted_count;
END $$;

-- check: the updated row has its original values again, no test rows are left
SELECT  r.rental_id,
        r.return_date,
        r.last_update,
        (r.return_date IS NOT DISTINCT FROM b.return_date AND
         r.last_update IS NOT DISTINCT FROM b.last_update)      AS is_restored
FROM    public.rental r
INNER JOIN dcl_rental_backup b ON r.rental_id = b.rental_id;
-- output: 1 row, is_restored = true

SELECT  COUNT(*)    AS test_rows_left
FROM    public.rental r
WHERE   r.return_date = TIMESTAMPTZ '2000-01-01 00:00:00+00';
-- output: 0

DROP TABLE IF EXISTS pg_temp.dcl_rental_backup;
