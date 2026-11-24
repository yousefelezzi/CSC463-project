# ER diagram: `water` schema (PostgreSQL)

GitHub renders this Mermaid diagram directly. For the report, paste the code block into <https://mermaid.live> and export it as PNG or SVG.

```mermaid
erDiagram
    region ||--o{ country : "classifies"
    income_level ||--o{ country : "classifies"
    country ||--o| un_area : "is mapped from"
    country ||--o{ wb_observation : "has"
    country ||--o{ un_stress_observation : "has"
    indicator ||--o{ wb_observation : "measures"
    sector |o--o{ indicator : "groups"
    sector ||--|| activity : "is reported as"
    activity ||--o{ un_stress_observation : "measures"
    reporting_type ||--o{ un_stress_observation : "qualifies"
    nature ||--o{ un_stress_observation : "qualifies"
    observation_status ||--o{ un_stress_observation : "qualifies"

    region {
        smallint region_id PK
        varchar region_name UK "NOT NULL"
    }
    income_level {
        smallint income_id PK "CHECK 1-4 (sort order)"
        varchar income_name UK "NOT NULL"
    }
    country {
        char3 country_code PK "WB economy code, shared key with MongoDB"
        char2 iso2_code UK
        varchar country_name UK "NOT NULL"
        smallint region_id FK
        smallint income_id FK
        varchar capital_city
        numeric longitude "CHECK -180..180"
        numeric latitude "CHECK -90..90"
        varchar metadata_source "NOT NULL"
    }
    un_area {
        int un_area_code PK
        varchar un_area_name "NOT NULL"
        varchar area_type "CHECK country_or_territory | aggregate"
        char3 country_code FK,UK "NULL only for aggregates"
        varchar mapping_method "NOT NULL"
    }
    sector {
        smallint sector_id PK
        varchar sector_name UK "NOT NULL"
        boolean is_total "NOT NULL"
    }
    activity {
        varchar activity_code PK "UN code list"
        varchar activity_name "NOT NULL"
        varchar sdmx_code UK "NOT NULL"
        smallint sector_id FK,UK "NOT NULL"
    }
    reporting_type {
        char1 reporting_type PK
        varchar description "NOT NULL"
    }
    nature {
        varchar nature_code PK
        varchar description "NOT NULL"
    }
    observation_status {
        char1 status_code PK
        varchar description "NOT NULL"
    }
    indicator {
        varchar indicator_code PK "WDI code"
        text indicator_name "NOT NULL"
        varchar panel_column UK "NOT NULL"
        varchar unit "NOT NULL"
        smallint sector_id FK
        text source_organization
        text source_file UK "NOT NULL"
    }
    stress_level {
        smallint level_id PK "CHECK 1-5"
        varchar level_name UK "NOT NULL"
        numeric lower_pct UK "NOT NULL"
        numeric upper_pct UK "NULL = no upper bound"
    }
    wb_observation {
        char3 country_code PK,FK
        varchar indicator_code PK,FK
        smallint year PK "CHECK 1960-2100"
        text raw_value
        numeric value "CHECK >= 0; shares <= 100"
        varchar value_status "observed | missing | invalid"
        boolean is_outlier_iqr "NOT NULL"
    }
    un_stress_observation {
        char3 country_code PK,FK
        smallint year PK "CHECK 2000-2100"
        varchar activity_code PK,FK
        char1 reporting_type PK,FK
        text raw_value "NOT NULL"
        numeric value "CHECK >= 0"
        varchar value_status "observed | invalid"
        boolean is_outlier_iqr "NOT NULL"
        varchar nature_code FK "NOT NULL"
        char1 status_code FK "NOT NULL"
        varchar data_source
    }
```

`stress_level` has no foreign key. Queries and views join it by range (`lower_pct < value <= upper_pct`) to classify total stress using the FAO SDG 6.4.2 thresholds.

## Why this is in third normal form

| Rule | How the schema meets it |
| --- | --- |
| **1NF**: atomic values, no repeating groups | The wide WDI panel (one column per indicator) is stored long, as one row per country × indicator × year. Nested UN attributes are reduced to two scalar codes. The nested JSON itself goes to MongoDB. |
| **2NF**: no partial dependency on part of a composite key | In the clean CSV, `unit` and `source_file` depend only on `indicator_code`, so they moved to `indicator`. `country_name` depends only on `country_code`, so it stays in `country`. `activity_name` depends only on `activity_code`, so it moved to `activity`. |
| **3NF**: no transitive dependency | `country → region_name` and `country → income_level` became foreign keys to `region` and `income_level`. `un_area_code ↔ country_code` is one-to-one for countries. Observations store only `country_code`, and the crosswalk lives in `un_area`. |

Deliberate denormalisation only happens in **views** (`vw_powerbi_*`), never in base tables.
