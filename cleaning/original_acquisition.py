import json, pathlib, requests
raw = pathlib.Path("data/raw"); raw.mkdir(parents=True, exist_ok=True)

# UN SDG 6.4.2 water stress, every country, every sector (loop over pages)
url = "https://unstats.un.org/SDGAPI/v1/sdg/Series/Data"
records, page = [], 1
while True:
    r = requests.get(url, params={"seriesCode": "ER_H2O_STRESS",
                                  "page": page, "pageSize": 1000}, timeout=60).json()
    if page == 1:
        codes = {"dimensions": r["dimensions"], "attributes": r["attributes"]}
    records += r["data"]
    if page >= r["totalPages"]:
        break
    page += 1
json.dump(records, open(raw / "sdg_642_water_stress.json", "w"))
json.dump(codes, open(raw / "sdg_642_codelists.json", "w"))  # decodes Activity etc.

# World Bank country metadata
wb = requests.get("https://api.worldbank.org/v2/country",
                  params={"format": "json", "per_page": 400}, timeout=60).json()
json.dump(wb[1], open(raw / "wb_countries.json", "w"))