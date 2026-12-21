/*
   Tested on PostgreSQL 16

   The script is RERUNNABLE: every object is created with IF NOT EXISTS or
   CREATE OR REPLACE, constraints are dropped (IF EXISTS) before they are
   added, every INSERT is protected by ON CONFLICT DO NOTHING or NOT EXISTS
   on a natural key, and the function calls in section 8 are guarded, so
   running it again produces no errors and no duplicate rows.

   Every object is written with its schema (real_estate.<object>), so the
   script does not depend on the session search_path.

   Naming rules used for all constraints:
     pk_<table>              primary key
     fk_<child>_<parent>     foreign key
     uq_<table>_<columns>    unique
     chk_<table>_<rule>      check

   Sections
     0. Database and schema
     1. Tables (DDL, parent tables first)
     2. CHECK / UNIQUE / NOT NULL constraints added with ALTER TABLE
     3. Sample data (DML)
     4. Function 5.1 - update one column of one row in PROPERTY
     5. Function 5.2 - add a new deal (transaction) by natural keys
     6. View - analytics for the most recent quarter
     7. Read-only manager role
     8. Function calls (tests), rerunnable
*/


/*
   0. DATABASE AND SCHEMA
   CREATE DATABASE cannot run inside a transaction or a DO block, and
   PostgreSQL has no CREATE DATABASE IF NOT EXISTS. To keep the script
   runnable in any client (psql, DBeaver, pgAdmin), the statement is left
   as a comment:

   1) Run this line once, on its own, while connected to "postgres":

      -- CREATE DATABASE real_estate_agency_db;

   2) Connect to real_estate_agency_db.
   3) Run the rest of this script (it can be rerun any number of times).
*/

-- dedicated schema keeps the domain objects apart from "public".
CREATE SCHEMA IF NOT EXISTS real_estate;


/*
   1. TABLES
   Order: parent tables (no foreign keys) first, then child tables.
   Surrogate keys: BIGINT GENERATED ALWAYS AS IDENTITY - the values are
          produced by the database only, so the DML never supplies them.
   Money: NUMERIC(14,2) - exact decimal arithmetic without float rounding
          errors, large enough for property prices in KZT.
   Text : VARCHAR(n) where a natural length limit exists, TEXT for free text.
*/

-- 1.1 city - reference table. It is separated from property so that the
-- city and region text is not repeated in every listing (3NF: the region
-- depends on the city, not on the property).

CREATE TABLE IF NOT EXISTS real_estate.city (
    city_id     BIGINT GENERATED ALWAYS AS IDENTITY,
    city_name   VARCHAR(100) NOT NULL,
    region_name VARCHAR(100) NOT NULL,
    CONSTRAINT pk_city PRIMARY KEY (city_id)
);

-- 1.2 property_type - lookup table: apartment, house, office and so on.
CREATE TABLE IF NOT EXISTS real_estate.property_type (
    property_type_id BIGINT GENERATED ALWAYS AS IDENTITY,
    type_name        VARCHAR(50) NOT NULL,
    CONSTRAINT pk_property_type PRIMARY KEY (property_type_id)
);

-- 1.3 feature - amenities a property may have (balcony, parking and so on).
CREATE TABLE IF NOT EXISTS real_estate.feature (
    feature_id   BIGINT GENERATED ALWAYS AS IDENTITY,
    feature_name VARCHAR(100) NOT NULL,
    CONSTRAINT pk_feature PRIMARY KEY (feature_id)
);

-- 1.4 client - buyers, sellers, tenants and landlords.
-- full_name is a STORED generated column: it always matches first_name and
-- last_name, cannot be written directly and is convenient for reports.
-- phone is VARCHAR, not a number, to keep "+" and leading zeros.

CREATE TABLE IF NOT EXISTS real_estate.client (
    client_id     BIGINT GENERATED ALWAYS AS IDENTITY,
    first_name    VARCHAR(50)  NOT NULL,
    last_name     VARCHAR(50)  NOT NULL,
    full_name     VARCHAR(101) GENERATED ALWAYS AS (first_name || ' ' || last_name) STORED,
    email         VARCHAR(255) NOT NULL,
    phone         VARCHAR(20),
    client_type   VARCHAR(20)  NOT NULL,
    registered_at TIMESTAMPTZ  NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT pk_client PRIMARY KEY (client_id)
);

-- 1.5 agent - employees of the agency.
-- commission_rate is a fraction (0.0300 = 3 %); NUMERIC(5,4) keeps 4 decimals.
CREATE TABLE IF NOT EXISTS real_estate.agent (
    agent_id        BIGINT GENERATED ALWAYS AS IDENTITY,
    first_name      VARCHAR(50)  NOT NULL,
    last_name       VARCHAR(50)  NOT NULL,
    full_name       VARCHAR(101) GENERATED ALWAYS AS (first_name || ' ' || last_name) STORED,
    email           VARCHAR(255) NOT NULL,
    phone           VARCHAR(20)  NOT NULL,
    hire_date       DATE         NOT NULL DEFAULT CURRENT_DATE,
    commission_rate NUMERIC(5,4) NOT NULL DEFAULT 0.0300,
    is_active       BOOLEAN      NOT NULL DEFAULT TRUE,
    CONSTRAINT pk_agent PRIMARY KEY (agent_id)
);

-- 1.6 property - a listed real estate object (child of property_type, city
-- and client). price_per_sqm is GENERATED ALWAYS AS ... STORED from price and
-- area, so it is always in sync. room_count is SMALLINT because a property
-- never has more than 32 767 rooms.

CREATE TABLE IF NOT EXISTS real_estate.property (
    property_id      BIGINT GENERATED ALWAYS AS IDENTITY,
    property_type_id BIGINT        NOT NULL,
    city_id          BIGINT        NOT NULL,
    owner_client_id  BIGINT        NOT NULL,
    street_address   VARCHAR(200)  NOT NULL,
    area_sqm         NUMERIC(8,2)  NOT NULL,
    room_count       SMALLINT      NOT NULL,
    listing_price    NUMERIC(14,2) NOT NULL,
    price_per_sqm    NUMERIC(14,2) GENERATED ALWAYS AS (ROUND(listing_price / area_sqm, 2)) STORED,
    listed_date      DATE          NOT NULL DEFAULT CURRENT_DATE,
    status           VARCHAR(20)   NOT NULL DEFAULT 'available',
    CONSTRAINT pk_property PRIMARY KEY (property_id),
    CONSTRAINT fk_property_property_type FOREIGN KEY (property_type_id) REFERENCES real_estate.property_type (property_type_id),
    CONSTRAINT fk_property_city          FOREIGN KEY (city_id)          REFERENCES real_estate.city (city_id),
    CONSTRAINT fk_property_client        FOREIGN KEY (owner_client_id)  REFERENCES real_estate.client (client_id)
);

-- 1.7 property_feature - bridge table that resolves the MANY-TO-MANY
-- relationship property <-> feature. The composite primary key prevents the
-- same feature from being linked to the same property twice. ON DELETE
-- CASCADE: when a property is deleted, its feature links have no meaning.

CREATE TABLE IF NOT EXISTS real_estate.property_feature (
    property_id BIGINT NOT NULL,
    feature_id  BIGINT NOT NULL,
    CONSTRAINT pk_property_feature PRIMARY KEY (property_id, feature_id),
    CONSTRAINT fk_property_feature_property FOREIGN KEY (property_id) REFERENCES real_estate.property (property_id) ON DELETE CASCADE,
    CONSTRAINT fk_property_feature_feature  FOREIGN KEY (feature_id)  REFERENCES real_estate.feature (feature_id)
);

-- 1.8 viewing - a client visits a property together with an agent.
-- client_feedback is optional, so it is the only nullable column.

CREATE TABLE IF NOT EXISTS real_estate.viewing (
    viewing_id       BIGINT GENERATED ALWAYS AS IDENTITY,
    property_id      BIGINT      NOT NULL,
    client_id        BIGINT      NOT NULL,
    agent_id         BIGINT      NOT NULL,
    viewing_datetime TIMESTAMPTZ NOT NULL,
    client_feedback  TEXT,
    CONSTRAINT pk_viewing PRIMARY KEY (viewing_id),
    CONSTRAINT fk_viewing_property FOREIGN KEY (property_id) REFERENCES real_estate.property (property_id),
    CONSTRAINT fk_viewing_client   FOREIGN KEY (client_id)   REFERENCES real_estate.client (client_id),
    CONSTRAINT fk_viewing_agent    FOREIGN KEY (agent_id)    REFERENCES real_estate.agent (agent_id)
);

-- 1.9 deal - the TRANSACTION table: a sale or a rental closed by an agent.
-- client_id is the buyer or tenant. deal_amount is the sale price or the
-- monthly rent. commission_rate is copied from the agent at the moment of
-- the deal: it is a fact of the deal and must not change if the agent's
-- rate changes later. commission_amount is derived from it as a STORED
-- generated column

CREATE TABLE IF NOT EXISTS real_estate.deal (
    deal_id           BIGINT GENERATED ALWAYS AS IDENTITY,
    property_id       BIGINT        NOT NULL,
    client_id         BIGINT        NOT NULL,
    agent_id          BIGINT        NOT NULL,
    deal_type         VARCHAR(10)   NOT NULL,
    deal_date         DATE          NOT NULL DEFAULT CURRENT_DATE,
    deal_amount       NUMERIC(14,2) NOT NULL,
    commission_rate   NUMERIC(5,4)  NOT NULL,
    commission_amount NUMERIC(14,2) GENERATED ALWAYS AS (ROUND(deal_amount * commission_rate, 2)) STORED,
    CONSTRAINT pk_deal PRIMARY KEY (deal_id),
    CONSTRAINT fk_deal_property FOREIGN KEY (property_id) REFERENCES real_estate.property (property_id),
    CONSTRAINT fk_deal_client   FOREIGN KEY (client_id)   REFERENCES real_estate.client (client_id),
    CONSTRAINT fk_deal_agent    FOREIGN KEY (agent_id)    REFERENCES real_estate.agent (agent_id)
);


/*
   2. CONSTRAINTS ADDED WITH ALTER TABLE
   ADD CONSTRAINT has no IF NOT EXISTS, so each constraint is first dropped
   with DROP CONSTRAINT IF EXISTS. This keeps the script rerunnable.
*/

-- CHECK constraints

-- chk_deal_date_after_2026: the agency registers deals in this system only
-- from 2026 (task requirement: date greater than 1 January 2026).

ALTER TABLE real_estate.deal DROP CONSTRAINT IF EXISTS chk_deal_date_after_2026;
ALTER TABLE real_estate.deal ADD CONSTRAINT chk_deal_date_after_2026
    CHECK (deal_date > DATE '2026-01-01');

-- chk_viewing_datetime_after_2026: the same rule for viewings, so that no
-- viewing is dated before the system started.

ALTER TABLE real_estate.viewing DROP CONSTRAINT IF EXISTS chk_viewing_datetime_after_2026;
ALTER TABLE real_estate.viewing ADD CONSTRAINT chk_viewing_datetime_after_2026
    CHECK (viewing_datetime > TIMESTAMPTZ '2026-01-01 00:00:00+00');

-- chk_property_area_positive: a measured area must be greater than zero;
-- zero would also cause division by zero in price_per_sqm.

ALTER TABLE real_estate.property DROP CONSTRAINT IF EXISTS chk_property_area_positive;
ALTER TABLE real_estate.property ADD CONSTRAINT chk_property_area_positive
    CHECK (area_sqm > 0);

-- chk_property_price_non_negative: a listing price cannot be negative
-- (zero is allowed for a property listed "price on request").

ALTER TABLE real_estate.property DROP CONSTRAINT IF EXISTS chk_property_price_non_negative;
ALTER TABLE real_estate.property ADD CONSTRAINT chk_property_price_non_negative
    CHECK (listing_price >= 0);

-- chk_property_room_count_non_negative: the number of rooms cannot be
-- negative (zero is valid for a land plot).

ALTER TABLE real_estate.property DROP CONSTRAINT IF EXISTS chk_property_room_count_non_negative;
ALTER TABLE real_estate.property ADD CONSTRAINT chk_property_room_count_non_negative
    CHECK (room_count >= 0);

-- chk_deal_amount_positive: a closed deal always has a real amount, so zero
-- and negative amounts are rejected.

ALTER TABLE real_estate.deal DROP CONSTRAINT IF EXISTS chk_deal_amount_positive;
ALTER TABLE real_estate.deal ADD CONSTRAINT chk_deal_amount_positive
    CHECK (deal_amount > 0);

-- chk_property_status_values: a property can only be in one of these listing
-- states. A CHECK is used instead of an ENUM type because it is easier to
-- change later with ALTER TABLE.

ALTER TABLE real_estate.property DROP CONSTRAINT IF EXISTS chk_property_status_values;
ALTER TABLE real_estate.property ADD CONSTRAINT chk_property_status_values
    CHECK (status IN ('available', 'reserved', 'sold', 'rented', 'withdrawn'));

-- chk_deal_type_values: the agency closes only two kinds of deals - a sale
-- or a rental.

ALTER TABLE real_estate.deal DROP CONSTRAINT IF EXISTS chk_deal_type_values;
ALTER TABLE real_estate.deal ADD CONSTRAINT chk_deal_type_values
    CHECK (deal_type IN ('sale', 'rent'));

-- chk_client_type_values: the main role of a client in the agency; only these
-- four roles exist in the business.

ALTER TABLE real_estate.client DROP CONSTRAINT IF EXISTS chk_client_type_values;
ALTER TABLE real_estate.client ADD CONSTRAINT chk_client_type_values
    CHECK (client_type IN ('buyer', 'seller', 'tenant', 'landlord'));

-- chk_agent_commission_rate_range: an agent's commission is a fraction from
-- 0 % to 20 %; this stops typing errors such as 3 instead of 0.03.

ALTER TABLE real_estate.agent DROP CONSTRAINT IF EXISTS chk_agent_commission_rate_range;
ALTER TABLE real_estate.agent ADD CONSTRAINT chk_agent_commission_rate_range
    CHECK (commission_rate BETWEEN 0 AND 0.20);

-- chk_deal_commission_rate_range: the rate copied into a deal follows the same
-- 0-20 % rule as the agent's rate.

ALTER TABLE real_estate.deal DROP CONSTRAINT IF EXISTS chk_deal_commission_rate_range;
ALTER TABLE real_estate.deal ADD CONSTRAINT chk_deal_commission_rate_range
    CHECK (commission_rate BETWEEN 0 AND 0.20);

-- chk_client_email_format: a simple format check (text@text.domain), so that
-- an e-mail, which is the natural key of a client, is not saved with typos
-- like a missing "@".

ALTER TABLE real_estate.client DROP CONSTRAINT IF EXISTS chk_client_email_format;
ALTER TABLE real_estate.client ADD CONSTRAINT chk_client_email_format
    CHECK (email ~* '^[^@\s]+@[^@\s]+\.[a-z]{2,}$');

-- chk_agent_email_format: the same format check for agents, whose e-mail is
-- also their natural key.

ALTER TABLE real_estate.agent DROP CONSTRAINT IF EXISTS chk_agent_email_format;
ALTER TABLE real_estate.agent ADD CONSTRAINT chk_agent_email_format
    CHECK (email ~* '^[^@\s]+@[^@\s]+\.[a-z]{2,}$');

--UNIQUE constraints (natural keys)
-- They prevent duplicate rows and are the targets of ON CONFLICT in the DML.

-- uq_city_name_region: a city name is unique within its region.
ALTER TABLE real_estate.city DROP CONSTRAINT IF EXISTS uq_city_name_region;
ALTER TABLE real_estate.city ADD CONSTRAINT uq_city_name_region
    UNIQUE (city_name, region_name);

-- uq_property_type_name: each property type exists only once.
ALTER TABLE real_estate.property_type DROP CONSTRAINT IF EXISTS uq_property_type_name;
ALTER TABLE real_estate.property_type ADD CONSTRAINT uq_property_type_name
    UNIQUE (type_name);

-- uq_feature_name: each feature exists only once.
ALTER TABLE real_estate.feature DROP CONSTRAINT IF EXISTS uq_feature_name;
ALTER TABLE real_estate.feature ADD CONSTRAINT uq_feature_name
    UNIQUE (feature_name);

-- uq_client_email: the e-mail identifies a client; two clients cannot share it.
ALTER TABLE real_estate.client DROP CONSTRAINT IF EXISTS uq_client_email;
ALTER TABLE real_estate.client ADD CONSTRAINT uq_client_email
    UNIQUE (email);

-- uq_agent_email: the e-mail identifies an agent; two agents cannot share it.
ALTER TABLE real_estate.agent DROP CONSTRAINT IF EXISTS uq_agent_email;
ALTER TABLE real_estate.agent ADD CONSTRAINT uq_agent_email
    UNIQUE (email);

-- uq_property_address_city: one address in one city is one property.
ALTER TABLE real_estate.property DROP CONSTRAINT IF EXISTS uq_property_address_city;
ALTER TABLE real_estate.property ADD CONSTRAINT uq_property_address_city
    UNIQUE (street_address, city_id);

-- uq_deal_property_client_type: the same client cannot buy, or rent, the same
-- property twice.
ALTER TABLE real_estate.deal DROP CONSTRAINT IF EXISTS uq_deal_property_client_type;
ALTER TABLE real_estate.deal ADD CONSTRAINT uq_deal_property_client_type
    UNIQUE (property_id, client_id, deal_type);

-- uq_viewing_property_client_datetime: a client cannot be booked for two
-- viewings of the same property at the same moment.
ALTER TABLE real_estate.viewing DROP CONSTRAINT IF EXISTS uq_viewing_property_client_datetime;
ALTER TABLE real_estate.viewing ADD CONSTRAINT uq_viewing_property_client_datetime
    UNIQUE (property_id, client_id, viewing_datetime);

-- NOT NULL added with ALTER TABLE

-- client.phone: the agency must always be able to call a client, so the phone
-- number is required. SET NOT NULL can be run again without an error.
ALTER TABLE real_estate.client ALTER COLUMN phone SET NOT NULL;


/*
   3. SAMPLE DATA (DML)
   - No surrogate key values are inserted; IDENTITY generates them.
   - Foreign keys are found by NATURAL keys through joins, never by
     hardcoded ids. Text joins use LOWER() on both sides, so they do not
     depend on upper or lower case.
   - Dates are relative to CURRENT_DATE, so the data always covers the last
     3 months whenever the script is run.
   - Columns with a DEFAULT (status, registered_at, is_active and so on) are
     left out of the column list, so the DEFAULT value is applied.
   - ON CONFLICT DO NOTHING or NOT EXISTS on the natural key prevents
     duplicates when the script is run again.
*/

INSERT INTO real_estate.city (city_name, region_name)
VALUES ('Astana',    'Astana City'),
       ('Almaty',    'Almaty City'),
       ('Shymkent',  'Shymkent City'),
       ('Karaganda', 'Karaganda Region'),
       ('Aktobe',    'Aktobe Region'),
       ('Atyrau',    'Atyrau Region')
ON CONFLICT ON CONSTRAINT uq_city_name_region DO NOTHING;

INSERT INTO real_estate.property_type (type_name)
VALUES ('apartment'), ('house'), ('townhouse'), ('office'), ('retail space'), ('land plot')
ON CONFLICT ON CONSTRAINT uq_property_type_name DO NOTHING;

INSERT INTO real_estate.feature (feature_name)
VALUES ('balcony'), ('underground parking'), ('furnished'), ('elevator'),
       ('air conditioning'), ('garden'), ('security'), ('renovated')
ON CONFLICT ON CONSTRAINT uq_feature_name DO NOTHING;

-- registered_at is left out, so DEFAULT CURRENT_TIMESTAMP is applied.
INSERT INTO real_estate.client (first_name, last_name, email, phone, client_type)
VALUES ('Dana',    'Seitkali',  'dana.seitkali@mail.kz',     '+77011112233', 'seller'),
       ('Arman',   'Bekov',     'arman.bekov@mail.kz',       '+77012223344', 'landlord'),
       ('Madina',  'Utepova',   'madina.utepova@mail.kz',    '+77013334455', 'seller'),
       ('Yerlan',  'Zhaksybek', 'yerlan.zhaksybek@mail.kz',  '+77014445566', 'landlord'),
       ('Aliya',   'Nurlanova', 'aliya.nurlanova@mail.kz',   '+77015556677', 'buyer'),
       ('Timur',   'Kassymov',  'timur.kassymov@mail.kz',    '+77016667788', 'tenant'),
       ('Saule',   'Abenova',   'saule.abenova@mail.kz',     '+77017778899', 'buyer'),
       ('Nurlan',  'Ismailov',  'nurlan.ismailov@mail.kz',   '+77018889900', 'tenant'),
       ('Kamila',  'Ospanova',  'kamila.ospanova@mail.kz',   '+77019990011', 'buyer'),
       ('Daniyar', 'Tulegenov', 'daniyar.tulegenov@mail.kz', '+77020001122', 'tenant')
ON CONFLICT ON CONSTRAINT uq_client_email DO NOTHING;

-- is_active is left out, so DEFAULT TRUE is applied. commission_rate is given
-- here because these agents have individual rates.
INSERT INTO real_estate.agent (first_name, last_name, email, phone, hire_date, commission_rate)
VALUES ('Aigerim',   'Sultanova', 'a.sultanova@homekey.kz', '+77071230001', CURRENT_DATE - INTERVAL '3 years',   0.0350),
       ('Bauyrzhan', 'Akhmetov',  'b.akhmetov@homekey.kz',  '+77071230002', CURRENT_DATE - INTERVAL '2 years',   0.0300),
       ('Zhanna',    'Mukanova',  'z.mukanova@homekey.kz',  '+77071230003', CURRENT_DATE - INTERVAL '18 months', 0.0250),
       ('Ruslan',    'Omarov',    'r.omarov@homekey.kz',    '+77071230004', CURRENT_DATE - INTERVAL '1 year',    0.0400)
ON CONFLICT ON CONSTRAINT uq_agent_email DO NOTHING;

-- commission_rate is left out for these agents, so DEFAULT 0.03 is applied.
INSERT INTO real_estate.agent (first_name, last_name, email, phone, hire_date)
VALUES ('Asel',  'Karimova', 'a.karimova@homekey.kz', '+77071230005', CURRENT_DATE - INTERVAL '8 months'),
       ('Marat', 'Zhunusov', 'm.zhunusov@homekey.kz', '+77071230006', CURRENT_DATE - INTERVAL '5 months')
ON CONFLICT ON CONSTRAINT uq_agent_email DO NOTHING;

-- status is left out, so DEFAULT 'available' is applied (it is updated after
-- the deals are inserted below).
INSERT INTO real_estate.property (property_type_id, city_id, owner_client_id, street_address,
                                  area_sqm, room_count, listing_price, listed_date)
SELECT pt.property_type_id,
       c.city_id,
       cl.client_id,
       v.street_address,
       v.area_sqm,
       v.room_count,
       v.listing_price,
       CURRENT_DATE - v.days_ago
FROM (VALUES
        ('apartment',    'Astana',    'dana.seitkali@mail.kz',    'Kabanbay Batyr Ave 11, apt 45',   78.50, 3,  42000000.00, 88),
        ('apartment',    'Almaty',    'arman.bekov@mail.kz',      'Abay Ave 150, apt 12',            54.00, 2,    350000.00, 85),
        ('house',        'Almaty',    'madina.utepova@mail.kz',   'Dostyk Ave 210',                 220.00, 6, 165000000.00, 80),
        ('office',       'Astana',    'yerlan.zhaksybek@mail.kz', 'Mangilik El Ave 55, office 3',   120.00, 4,    900000.00, 75),
        ('townhouse',    'Shymkent',  'dana.seitkali@mail.kz',    'Tauke Khan Ave 8',               140.00, 4,  58000000.00, 70),
        ('apartment',    'Karaganda', 'madina.utepova@mail.kz',   'Bukhar Zhyrau Ave 30, apt 7',     62.00, 2,  21000000.00, 65),
        ('retail space', 'Aktobe',    'yerlan.zhaksybek@mail.kz', 'Abilkayir Khan Ave 44',           95.00, 1,    600000.00, 60),
        ('land plot',    'Atyrau',    'arman.bekov@mail.kz',      'Satpayev St 3, plot 12',        1000.00, 0,  15000000.00, 55),
        ('apartment',    'Astana',    'madina.utepova@mail.kz',   'Turan Ave 19, apt 101',           45.00, 1,    250000.00, 40)
     ) AS v (type_name, city_name, owner_email, street_address, area_sqm, room_count, listing_price, days_ago)
JOIN real_estate.property_type pt ON LOWER(pt.type_name) = LOWER(v.type_name)
JOIN real_estate.city          c  ON LOWER(c.city_name)  = LOWER(v.city_name)
JOIN real_estate.client        cl ON LOWER(cl.email)     = LOWER(v.owner_email)
ON CONFLICT ON CONSTRAINT uq_property_address_city DO NOTHING;

-- Bridge table (many-to-many): rows are found by address, city and feature name.
INSERT INTO real_estate.property_feature (property_id, feature_id)
SELECT p.property_id,
       f.feature_id
FROM (VALUES
        ('Kabanbay Batyr Ave 11, apt 45', 'Astana',    'balcony'),
        ('Kabanbay Batyr Ave 11, apt 45', 'Astana',    'elevator'),
        ('Kabanbay Batyr Ave 11, apt 45', 'Astana',    'underground parking'),
        ('Abay Ave 150, apt 12',          'Almaty',    'furnished'),
        ('Abay Ave 150, apt 12',          'Almaty',    'balcony'),
        ('Dostyk Ave 210',                'Almaty',    'garden'),
        ('Dostyk Ave 210',                'Almaty',    'security'),
        ('Dostyk Ave 210',                'Almaty',    'renovated'),
        ('Mangilik El Ave 55, office 3',  'Astana',    'air conditioning'),
        ('Mangilik El Ave 55, office 3',  'Astana',    'security'),
        ('Tauke Khan Ave 8',              'Shymkent',  'garden'),
        ('Bukhar Zhyrau Ave 30, apt 7',   'Karaganda', 'renovated'),
        ('Turan Ave 19, apt 101',         'Astana',    'furnished'),
        ('Turan Ave 19, apt 101',         'Astana',    'elevator')
     ) AS v (street_address, city_name, feature_name)
JOIN real_estate.city     c ON LOWER(c.city_name)       = LOWER(v.city_name)
JOIN real_estate.property p ON LOWER(p.street_address)  = LOWER(v.street_address)
                           AND p.city_id                = c.city_id
JOIN real_estate.feature  f ON LOWER(f.feature_name)    = LOWER(v.feature_name)
ON CONFLICT ON CONSTRAINT pk_property_feature DO NOTHING;

-- Viewings during the last 3 months; client_feedback may be NULL.
-- The datetime is relative to CURRENT_DATE, so a rerun on another day would
-- compute a different value. That is why duplicates are prevented with
-- NOT EXISTS on the business key (same property, client and agent) and not
-- on the datetime.

INSERT INTO real_estate.viewing (property_id, client_id, agent_id, viewing_datetime, client_feedback)
SELECT p.property_id,
       cl.client_id,
       a.agent_id,
       CURRENT_DATE - v.days_ago + v.visit_time,   -- DATE - integer + TIME = TIMESTAMP
       v.feedback
FROM (VALUES
        ('Kabanbay Batyr Ave 11, apt 45', 'Astana',    'aliya.nurlanova@mail.kz',   'a.sultanova@homekey.kz', 84, TIME '11:00', 'Liked the view, asked about the price'),
        ('Abay Ave 150, apt 12',          'Almaty',    'timur.kassymov@mail.kz',    'b.akhmetov@homekey.kz',  80, TIME '18:30', 'Ready to sign a lease'),
        ('Dostyk Ave 210',                'Almaty',    'saule.abenova@mail.kz',     'z.mukanova@homekey.kz',  70, TIME '12:00', NULL),
        ('Mangilik El Ave 55, office 3',  'Astana',    'nurlan.ismailov@mail.kz',   'r.omarov@homekey.kz',    50, TIME '10:00', 'Needs more parking spaces'),
        ('Tauke Khan Ave 8',              'Shymkent',  'kamila.ospanova@mail.kz',   'a.karimova@homekey.kz',  45, TIME '15:00', 'Good location'),
        ('Bukhar Zhyrau Ave 30, apt 7',   'Karaganda', 'aliya.nurlanova@mail.kz',   'm.zhunusov@homekey.kz',  35, TIME '16:00', 'Too small for the family'),
        ('Bukhar Zhyrau Ave 30, apt 7',   'Karaganda', 'kamila.ospanova@mail.kz',   'm.zhunusov@homekey.kz',  30, TIME '17:00', NULL),
        ('Turan Ave 19, apt 101',         'Astana',    'daniyar.tulegenov@mail.kz', 'a.karimova@homekey.kz',  25, TIME '19:00', 'Wants to move in next week')
     ) AS v (street_address, city_name, client_email, agent_email, days_ago, visit_time, feedback)
JOIN real_estate.city     c  ON LOWER(c.city_name)      = LOWER(v.city_name)
JOIN real_estate.property p  ON LOWER(p.street_address) = LOWER(v.street_address)
                            AND p.city_id               = c.city_id
JOIN real_estate.client   cl ON LOWER(cl.email)         = LOWER(v.client_email)
JOIN real_estate.agent    a  ON LOWER(a.email)          = LOWER(v.agent_email)
WHERE NOT EXISTS (SELECT 1
                  FROM real_estate.viewing x
                  WHERE x.property_id = p.property_id
                    AND x.client_id   = cl.client_id
                    AND x.agent_id    = a.agent_id);

-- Deals (transactions) during the last 3 months.
-- commission_rate is taken from the agent row (not hardcoded);
-- commission_amount is calculated by the database (generated column).
INSERT INTO real_estate.deal (property_id, client_id, agent_id, deal_type, deal_date, deal_amount, commission_rate)
SELECT p.property_id,
       cl.client_id,
       a.agent_id,
       v.deal_type,
       CURRENT_DATE - v.days_ago,
       v.deal_amount,
       a.commission_rate
FROM (VALUES
        ('Kabanbay Batyr Ave 11, apt 45', 'Astana',    'aliya.nurlanova@mail.kz',   'a.sultanova@homekey.kz', 'sale', 78,  41000000.00),
        ('Abay Ave 150, apt 12',          'Almaty',    'timur.kassymov@mail.kz',    'b.akhmetov@homekey.kz',  'rent', 76,    340000.00),
        ('Dostyk Ave 210',                'Almaty',    'saule.abenova@mail.kz',     'z.mukanova@homekey.kz',  'sale', 60, 160000000.00),
        ('Mangilik El Ave 55, office 3',  'Astana',    'nurlan.ismailov@mail.kz',   'r.omarov@homekey.kz',    'rent', 40,    880000.00),
        ('Tauke Khan Ave 8',              'Shymkent',  'kamila.ospanova@mail.kz',   'a.karimova@homekey.kz',  'sale', 30,  56500000.00),
        ('Bukhar Zhyrau Ave 30, apt 7',   'Karaganda', 'kamila.ospanova@mail.kz',   'm.zhunusov@homekey.kz',  'sale', 20,  20500000.00),
        ('Turan Ave 19, apt 101',         'Astana',    'daniyar.tulegenov@mail.kz', 'a.karimova@homekey.kz',  'rent', 15,    250000.00),
        ('Abilkayir Khan Ave 44',         'Aktobe',    'timur.kassymov@mail.kz',    'r.omarov@homekey.kz',    'rent', 10,    580000.00)
     ) AS v (street_address, city_name, client_email, agent_email, deal_type, days_ago, deal_amount)
JOIN real_estate.city     c  ON LOWER(c.city_name)      = LOWER(v.city_name)
JOIN real_estate.property p  ON LOWER(p.street_address) = LOWER(v.street_address)
                            AND p.city_id               = c.city_id
JOIN real_estate.client   cl ON LOWER(cl.email)         = LOWER(v.client_email)
JOIN real_estate.agent    a  ON LOWER(a.email)          = LOWER(v.agent_email)
ON CONFLICT ON CONSTRAINT uq_deal_property_client_type DO NOTHING;

-- Keep property.status consistent with the deals inserted above
-- (sale -> 'sold', rent -> 'rented'). Only properties that are still
-- 'available' are changed, so a rerun changes nothing.

UPDATE real_estate.property p
SET    status = CASE LOWER(d.deal_type) WHEN 'sale' THEN 'sold' ELSE 'rented' END
FROM   real_estate.deal d
WHERE  d.property_id   = p.property_id
  AND  LOWER(p.status) = 'available';


/*
   4. FUNCTION 5.1 - update one column of one row in PROPERTY
   Arguments: the primary key value, the column name and the new value
   (as text).
   - The column name is checked against the system catalog and quoted with
     format('%I'), so it cannot be used for SQL injection.
   - The new value is passed as a bind parameter ($1) and cast to the real
     data type of the column, so numbers, dates and text all work.
   - The primary key and generated columns cannot be updated.
*/
CREATE OR REPLACE FUNCTION real_estate.update_property_column(
    p_property_id BIGINT,
    p_column_name TEXT,
    p_new_value   TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
SET search_path = real_estate, pg_temp   -- a fixed search_path is a security best practice
AS $$
DECLARE
    v_column_name TEXT := LOWER(TRIM(p_column_name));
    v_data_type   TEXT;
    v_identity    "char";
    v_generated   "char";
    v_rows        INTEGER;
BEGIN
    SELECT format_type(a.atttypid, a.atttypmod),
           a.attidentity,
           a.attgenerated
    INTO   v_data_type, v_identity, v_generated
    FROM   pg_catalog.pg_attribute a
    WHERE  a.attrelid = 'real_estate.property'::regclass
      AND  a.attname  = v_column_name
      AND  a.attnum   > 0
      AND  NOT a.attisdropped;

    IF v_data_type IS NULL THEN
        RAISE EXCEPTION 'Column "%" does not exist in table property', p_column_name;
    END IF;

    IF v_identity <> '' OR v_generated <> '' THEN
        RAISE EXCEPTION 'Column "%" is a key or generated column and cannot be updated', p_column_name;
    END IF;

    EXECUTE format('UPDATE real_estate.property SET %I = $1::%s WHERE property_id = $2',
                   v_column_name, v_data_type)
    USING p_new_value, p_property_id;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows = 0 THEN
        RAISE EXCEPTION 'Property with id % not found', p_property_id;
    END IF;

    RETURN format('Property %s: column "%s" set to "%s"',
                  p_property_id, v_column_name, COALESCE(p_new_value, 'NULL'));
END;
$$;

COMMENT ON FUNCTION real_estate.update_property_column(BIGINT, TEXT, TEXT)
    IS 'Updates one column of one property row: (property_id, column_name, new_value)';


/*
   5. FUNCTION 5.2 - add a new DEAL (transaction) using NATURAL keys
   Arguments:
     property  -> street address + city name
     client    -> e-mail
     agent     -> e-mail
     deal_type -> 'sale' or 'rent'
     amount, date (DEFAULT CURRENT_DATE)
   All text lookups use LOWER() on both sides, so the case of the input
   does not matter. The agent's current commission rate is copied into the
   deal, and the property status changes to 'sold' or 'rented'.
   Returns a confirmation text and raises a NOTICE.
*/
CREATE OR REPLACE FUNCTION real_estate.add_deal(
    p_street_address TEXT,
    p_city_name      TEXT,
    p_client_email   TEXT,
    p_agent_email    TEXT,
    p_deal_type      TEXT,
    p_deal_amount    NUMERIC,
    p_deal_date      DATE DEFAULT CURRENT_DATE
)
RETURNS TEXT
LANGUAGE plpgsql
SET search_path = real_estate, pg_temp
AS $$
DECLARE
    v_property_id     BIGINT;
    v_property_status TEXT;
    v_client_id       BIGINT;
    v_agent_id        BIGINT;
    v_agent_rate      NUMERIC(5,4);
    v_deal_id         BIGINT;
    v_message         TEXT;
BEGIN
    -- Property by its natural key (address + city).
    SELECT p.property_id, p.status
    INTO   v_property_id, v_property_status
    FROM   real_estate.property p
    JOIN   real_estate.city c ON c.city_id = p.city_id
    WHERE  LOWER(p.street_address) = LOWER(p_street_address)
      AND  LOWER(c.city_name)      = LOWER(p_city_name);

    IF v_property_id IS NULL THEN
        RAISE EXCEPTION 'Property "%", % not found', p_street_address, p_city_name;
    END IF;

    IF LOWER(v_property_status) NOT IN ('available', 'reserved') THEN
        RAISE EXCEPTION 'Property "%" is not available (status: %)', p_street_address, v_property_status;
    END IF;

    -- Client by e-mail.
    SELECT client_id
    INTO   v_client_id
    FROM   real_estate.client
    WHERE  LOWER(email) = LOWER(p_client_email);

    IF v_client_id IS NULL THEN
        RAISE EXCEPTION 'Client with e-mail % not found', p_client_email;
    END IF;

    -- Active agent by e-mail, together with the current commission rate.
    SELECT agent_id, commission_rate
    INTO   v_agent_id, v_agent_rate
    FROM   real_estate.agent
    WHERE  LOWER(email) = LOWER(p_agent_email)
      AND  is_active;

    IF v_agent_id IS NULL THEN
        RAISE EXCEPTION 'Active agent with e-mail % not found', p_agent_email;
    END IF;

    -- deal_type, amount and date are validated by the CHECK constraints of the table.
    INSERT INTO real_estate.deal (property_id, client_id, agent_id, deal_type, deal_date, deal_amount, commission_rate)
    VALUES (v_property_id, v_client_id, v_agent_id, LOWER(p_deal_type),
            COALESCE(p_deal_date, CURRENT_DATE), p_deal_amount, v_agent_rate)
    ON CONFLICT ON CONSTRAINT uq_deal_property_client_type DO NOTHING
    RETURNING deal_id INTO v_deal_id;

    IF v_deal_id IS NULL THEN
        v_message := format('Deal for "%s" and client %s already exists - nothing inserted',
                            p_street_address, p_client_email);
        RAISE NOTICE '%', v_message;
        RETURN v_message;
    END IF;

    UPDATE real_estate.property
    SET    status = CASE LOWER(p_deal_type) WHEN 'sale' THEN 'sold' ELSE 'rented' END
    WHERE  property_id = v_property_id;

    v_message := format('Deal %s inserted successfully: %s of "%s" (%s), amount %s, agent %s',
                        v_deal_id, LOWER(p_deal_type), p_street_address, p_city_name,
                        p_deal_amount, p_agent_email);
    RAISE NOTICE '%', v_message;
    RETURN v_message;
END;
$$;

COMMENT ON FUNCTION real_estate.add_deal(TEXT, TEXT, TEXT, TEXT, TEXT, NUMERIC, DATE)
    IS 'Adds a sale or rent deal using natural keys (address + city, client e-mail, agent e-mail)';


/*
   6. VIEW - analytics for the most recent quarter that has deals
   The quarter is found dynamically with MAX(deal_date), so nothing is
   hardcoded. Only business columns are shown (no surrogate keys), and
   GROUP BY returns one row per agent and deal type, so there are no
   duplicates.
*/
CREATE OR REPLACE VIEW real_estate.v_last_quarter_deal_analytics AS
WITH last_quarter AS (
    SELECT date_trunc('quarter', MAX(deal_date))::DATE AS quarter_start
    FROM   real_estate.deal
)
SELECT to_char(lq.quarter_start, 'YYYY "Q"Q')                  AS quarter,
       a.full_name                                              AS agent_name,
       d.deal_type,
       COUNT(*)                                                 AS deals_count,
       SUM(d.deal_amount)                                       AS total_deal_amount,
       ROUND(AVG(d.deal_amount), 2)                             AS avg_deal_amount,
       SUM(d.commission_amount)                                 AS total_commission,
       string_agg(DISTINCT c.city_name, ', ' ORDER BY c.city_name) AS cities
FROM   real_estate.deal d
JOIN   last_quarter lq         ON d.deal_date >= lq.quarter_start
                              AND d.deal_date <  lq.quarter_start + INTERVAL '3 months'
JOIN   real_estate.agent    a  ON a.agent_id    = d.agent_id
JOIN   real_estate.property p  ON p.property_id = d.property_id
JOIN   real_estate.city     c  ON c.city_id     = p.city_id
GROUP  BY lq.quarter_start, a.full_name, d.deal_type
ORDER  BY total_commission DESC;

COMMENT ON VIEW real_estate.v_last_quarter_deal_analytics
    IS 'Deals, turnover and commission per agent and deal type for the latest quarter';


/*
   7. READ-ONLY ROLE FOR THE MANAGER
   Least-privilege principles:
   - LOGIN, but NOSUPERUSER, NOCREATEDB, NOCREATEROLE and NOREPLICATION;
   - a limited number of connections;
   - only CONNECT on this database, USAGE on the schema and SELECT on the
     tables and the view;
   - every session of the role is read-only by default;
   - PUBLIC loses the default rights to create objects and run the functions.

   PASSWORD: the role is created WITHOUT a password, so no secret is stored
   in this file or in Git. A role without a password cannot log in with
   password authentication, so the account stays closed until the DBA sets
   the password separately, for example in psql:

       \password manager_readonly

   (\password sends only the hashed value to the server and does not save it
   in the shell history or in the server log). In pgAdmin or DBeaver the
   password can be set in the role properties dialog.
   A rerun does not touch an existing role, so a password set later is kept.
*/
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'manager_readonly') THEN
        CREATE ROLE manager_readonly
            LOGIN
            NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOINHERIT
            CONNECTION LIMIT 5;
    END IF;
END;
$$;

ALTER ROLE manager_readonly SET default_transaction_read_only = on;

-- database-level rights. current_database() avoids hardcoding the name.
DO $$
BEGIN
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO manager_readonly', current_database());
END;
$$;

REVOKE CREATE  ON SCHEMA public FROM PUBLIC;
REVOKE ALL     ON SCHEMA real_estate FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA real_estate FROM PUBLIC;

GRANT USAGE  ON SCHEMA real_estate TO manager_readonly;
GRANT SELECT ON ALL TABLES IN SCHEMA real_estate TO manager_readonly;   -- includes the view

-- tables created later in this schema will also be readable by the manager.
ALTER DEFAULT PRIVILEGES IN SCHEMA real_estate GRANT SELECT ON TABLES TO manager_readonly;


/*
   8. FUNCTION CALLS (TESTS)
   Both functions are called here, so the result is visible in the script.
   - The property is always found by its natural key (address + city), never
     by a hardcoded id.
   - The calls are RERUNNABLE:
       8.1 sets a fixed value, so a second run writes the same value again;
       8.2 runs add_deal only while the property is still 'available'. After
           the first run the plot is 'sold', so a rerun skips the call with a
           NOTICE instead of failing with "not available".
       8.3 shows that the function rejects wrong input: each bad call is
           caught by an EXCEPTION handler and printed as a NOTICE, so the
           script does not stop.
*/

-- 8.1 update_property_column: lower the listing price of the land plot in
-- Atyrau before it is sold. The id is looked up by address and city.
SELECT real_estate.update_property_column(
           (SELECT p.property_id
            FROM   real_estate.property p
            JOIN   real_estate.city     c ON c.city_id = p.city_id
            WHERE  LOWER(p.street_address) = LOWER('Satpayev St 3, plot 12')
              AND  LOWER(c.city_name)      = LOWER('Atyrau')),
           'listing_price',
           '14800000') AS update_result;

-- 8.2 add_deal: sell the same plot, guarded by its status.
DO $$
DECLARE
    v_street_address CONSTANT TEXT := 'Satpayev St 3, plot 12';
    v_city_name      CONSTANT TEXT := 'Atyrau';
BEGIN
    IF EXISTS (SELECT 1
               FROM   real_estate.property p
               JOIN   real_estate.city     c ON c.city_id = p.city_id
               WHERE  LOWER(p.street_address) = LOWER(v_street_address)
                 AND  LOWER(c.city_name)      = LOWER(v_city_name)
                 AND  LOWER(p.status)         = 'available') THEN
        PERFORM real_estate.add_deal(v_street_address, v_city_name,
                                     'saule.abenova@mail.kz', 'b.akhmetov@homekey.kz',
                                     'sale', 14500000);
    ELSE
        RAISE NOTICE 'Property "%" (%) is no longer available - add_deal skipped',
                     v_street_address, v_city_name;
    END IF;
END;
$$;

-- 8.3 negative tests: each call must fail; the error is shown as a NOTICE.
DO $$
DECLARE
    v_plot_id BIGINT;
BEGIN
    SELECT p.property_id
    INTO   v_plot_id
    FROM   real_estate.property p
    JOIN   real_estate.city     c ON c.city_id = p.city_id
    WHERE  LOWER(p.street_address) = LOWER('Satpayev St 3, plot 12')
      AND  LOWER(c.city_name)      = LOWER('Atyrau');

    BEGIN   -- a generated column cannot be updated
        PERFORM real_estate.update_property_column(v_plot_id, 'price_per_sqm', '1');
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'Expected error: %', SQLERRM;
    END;

    BEGIN   -- an unknown column is rejected
        PERFORM real_estate.update_property_column(v_plot_id, 'no_such_column', '1');
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'Expected error: %', SQLERRM;
    END;

    BEGIN   -- a sold property cannot be sold again
        PERFORM real_estate.add_deal('Satpayev St 3, plot 12', 'Atyrau',
                                     'kamila.ospanova@mail.kz', 'b.akhmetov@homekey.kz',
                                     'sale', 14000000);
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'Expected error: %', SQLERRM;
    END;
END;
$$;


/*
   QUICK CHECKS (read only, safe to rerun)
*/
SELECT 'city' AS table_name, COUNT(*) AS row_count FROM real_estate.city
UNION ALL SELECT 'property_type',    COUNT(*) FROM real_estate.property_type
UNION ALL SELECT 'feature',          COUNT(*) FROM real_estate.feature
UNION ALL SELECT 'client',           COUNT(*) FROM real_estate.client
UNION ALL SELECT 'agent',            COUNT(*) FROM real_estate.agent
UNION ALL SELECT 'property',         COUNT(*) FROM real_estate.property
UNION ALL SELECT 'property_feature', COUNT(*) FROM real_estate.property_feature
UNION ALL SELECT 'viewing',          COUNT(*) FROM real_estate.viewing
UNION ALL SELECT 'deal',             COUNT(*) FROM real_estate.deal;

SELECT * FROM real_estate.v_last_quarter_deal_analytics;
