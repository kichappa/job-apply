"""Simplify's public internship / new-grad lists (github.com/SimplifyJobs). No login.

usage:
  simplify.py list [--season "Summer 2027"] [--countries us,ca] [--cat regex] [--q regex | --use-keywords]
                   [--days N] [--keep-blocked] [--newgrad] [--out file.json]
      prints simplify_id | company | title | locations | sponsorship | url   (employer's own link, cleaned)

Defaults come from config.search: season (else the next summer), countries from search.locations
("United States", "Canada", ...; default US). --use-keywords filters titles by config.search.keywords (OR).
Listings marked "Does Not Offer Sponsorship" or "U.S. Citizenship is Required" are dropped unless --keep-blocked
(or config.answers says no sponsorship is needed). Inactive and hidden listings are always dropped.
"""
import argparse, datetime, json, os, re, sys, time, urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from cleanurl import clean  # noqa: E402

CFG = Path(os.environ.get("JOB_APPLY_HOME", Path.home() / ".job-apply"))
UA = {"User-Agent": "Mozilla/5.0"}
FEED = "https://raw.githubusercontent.com/SimplifyJobs/{repo}/dev/.github/scripts/listings.json"
BLOCKED = ("Does Not Offer Sponsorship", "U.S. Citizenship is Required")

US_STATES = set("AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND "
                "OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC PR".split())
CA_PROV = set("ON BC QC AB MB NS NB NL PE SK YT NT NU".split())
COUNTRY = {"united states": "us", "usa": "us", "us": "us", "canada": "ca", "ca": "ca"}


def cfg():
    try:
        return json.loads((CFG / "config.json").read_text(encoding="utf-8"))
    except Exception:
        return {}


def default_season():
    t = datetime.date.today()
    return f"Summer {t.year + (1 if t.month >= 6 else 0)}"


def country_of(loc):
    """'us', 'ca', 'other' or '' (unknown, e.g. plain 'Remote') for one location string."""
    l = loc.strip()
    if re.search(r"\bcanada\b", l, re.I):
        return "ca"
    if re.search(r"\b(usa|united states|u\.s\.)\b", l, re.I):
        return "us"
    m = re.search(r",\s*([A-Z]{2})\b(?!.*,)", l)
    if m:
        return "us" if m.group(1) in US_STATES else "ca" if m.group(1) in CA_PROV else "other"
    if re.search(r"\b(nyc|new york|sf|san francisco|bay area|silicon valley|seattle|boston|chicago|austin|atlanta)\b", l, re.I):
        return "us"
    if re.search(r"\b(toronto|vancouver|montreal|waterloo|ottawa|calgary)\b", l, re.I):
        return "ca"
    return "" if re.search(r"\bremote\b", l, re.I) else "other"


def fetch(repo):
    for i in range(3):
        try:
            return json.loads(urllib.request.urlopen(urllib.request.Request(FEED.format(repo=repo), headers=UA), timeout=60).read())
        except Exception as e:
            err = e; time.sleep(5)
    sys.exit(f"could not fetch {repo}: {err}")


def listing(a):
    c = cfg(); s = c.get("search", {})
    season = a.season or s.get("season") or default_season()
    repo = "New-Grad-Positions" if a.newgrad else re.sub(r"\s+", "", season.title()) + "-Internships"
    want = {COUNTRY.get(x.strip().lower(), x.strip().lower()) for x in (a.countries.split(",") if a.countries else
            s.get("locations") or [s.get("location") or "United States"])}
    q = a.q or (r"\b(" + "|".join(map(re.escape, s["keywords"])) + r")\b" if a.use_keywords and s.get("keywords") else None)
    spons_needed = "no" not in str(c.get("answers", {}).get("sponsorship_now_or_future", "yes")).lower()
    since = time.time() - a.days * 86400 if a.days else 0
    out = []
    for x in fetch(repo):
        if not x.get("active") or not x.get("is_visible", True):
            continue
        if not a.newgrad and season not in x.get("terms", []):
            continue
        if x.get("date_posted", 0) < since:
            continue
        locs = x.get("locations") or []
        cs = {country_of(l) for l in locs}
        if not (cs & want or (cs <= {""} and "us" in want)):
            continue
        if x.get("sponsorship") in BLOCKED and spons_needed and not a.keep_blocked:
            continue
        if a.cat and not re.search(a.cat, x.get("category", ""), re.I):
            continue
        if q and not re.search(q, x.get("title", ""), re.I):
            continue
        out.append({"simplify_id": x["id"], "company": x["company_name"], "title": x["title"],
                    "location": "; ".join(locs), "sponsorship": x.get("sponsorship", ""), "category": x.get("category", ""),
                    "url": clean(x["url"]), "posted": datetime.date.fromtimestamp(x.get("date_posted", 0)).isoformat(),
                    "board": "simplify-github"})
    out.sort(key=lambda r: r["posted"], reverse=True)
    if a.out:
        Path(a.out).write_text(json.dumps(out, indent=1, ensure_ascii=False), encoding="utf-8")
    for r in out:
        print(r["simplify_id"][:8], "|", r["company"], "|", r["title"], "|", r["location"][:60], "|", r["sponsorship"], "|", r["url"])
    sys.stdout.flush()
    print(f"-- {len(out)} listings ({repo}, {season}, countries={','.join(sorted(want))})", file=sys.stderr)


if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] != "list":
        print(__doc__); sys.exit(0)
    p = argparse.ArgumentParser()
    p.add_argument("--season"); p.add_argument("--countries"); p.add_argument("--cat"); p.add_argument("--q")
    p.add_argument("--use-keywords", action="store_true", help="filter titles by config.search.keywords")
    p.add_argument("--days", type=int); p.add_argument("--keep-blocked", action="store_true")
    p.add_argument("--newgrad", action="store_true"); p.add_argument("--out")
    listing(p.parse_args(sys.argv[2:]))
