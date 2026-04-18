"""
figgy_backend/app/utils/disruption_client.py
==============================================
Async ingestion of external disruption signals per delivery zone.

- Weather: OpenWeatherMap current weather (rain + wind + condition text).
- Govt: NDMA RSS scan with MVP mock fallback.
- News: keyword scan over MVP mock headlines (or placeholder API hook).
- Social: MVP deterministic spike score (replace with Twitter/X or Meta
  CrowdTangle-style volume API — see fetch_social_signals docstring).

All four sources are combined under asyncio.gather with a 3s wall-clock cap.
Per-zone results are cached in-process for 300 seconds.
"""

from __future__ import annotations

import asyncio
import hashlib
import logging
import re
import time
import xml.etree.ElementTree as ET
import os
from typing import Any, Optional

import requests

from app.utils.weather_client import ZONE_COORDS

logger = logging.getLogger("FIGGY_DISRUPTION_CLIENT")

_CACHE_TTL_SECONDS = 300
# zone_id -> { "fetch_weather": (monotonic_ts, value), ... }
_per_method_cache: dict[str, dict[str, tuple[float, Any]]] = {}

# Keywords for news signal scan (case-insensitive)
_NEWS_KEYWORDS = (
    "protest",
    "block",
    "strike",
    "flood",
    "waterlog",
    "shutdown",
    "curfew",
)

# MVP mock headlines — replace with NewsAPI / Google News RSS when keys are available
_MVP_HEADLINES = [
    "Chennai metro: minor traffic block near Anna Salai during peak hour",
    "IMD: heavy rain may waterlog low-lying pockets in coastal Tamil Nadu",
    "City police issue advisory; no curfew in core zones",
    "Delivery partners report surge orders — routine social chatter",
    "Union protest called off after talks; services normal",
    "Strike threat lifted for suburban bus routes",
    "Flash flood warning for upstream catchment; city on watch",
]

_NDMA_RSS_URLS = (
    "https://ndma.gov.in/RSSFeed/1/rssfeed.xml",
    "https://www.ndma.gov.in/RSSFeed/1/rssfeed.xml",
)


def _normalize_zone_id(zone_id: str) -> str:
    z = zone_id.strip()
    if not z:
        return "Central"
    key = z[0].upper() + z[1:].lower() if len(z) > 1 else z.upper()
    return key if key in ZONE_COORDS else "Central"


def _cache_get(zone: str, method_key: str) -> Optional[Any]:
    row = _per_method_cache.get(zone, {}).get(method_key)
    if not row:
        return None
    ts, val = row
    if time.monotonic() - ts > _CACHE_TTL_SECONDS:
        _per_method_cache.get(zone, {}).pop(method_key, None)
        return None
    return val


def _cache_set(zone: str, method_key: str, value: Any) -> None:
    _per_method_cache.setdefault(zone, {})[method_key] = (time.monotonic(), value)


class DisruptionClient:
    """
    Fetches weather, government alerts, news keyword signals, and social spike
    score for a Figgy delivery zone. Uses asyncio and a 300s per-zone cache.
    """

    def _sync_fetch_weather_owm(self, zone: str) -> dict:
        """Call OWM current weather; map to rain_mm, wind_kmh, condition."""
        api_key = os.environ.get("OPENWEATHER_API_KEY", "").strip()
        demo = os.environ.get("DEMO_MODE", "false").lower() in (
            "true",
            "1",
            "yes",
        )
        if demo or not api_key:
            # Deterministic demo numbers per zone
            h = hashlib.sha256(zone.encode()).hexdigest()
            rain = int(h[:2], 16) / 10.0 % 12.0
            wind = 8.0 + (int(h[2:4], 16) % 20)
            return {
                "rain_mm": round(rain, 2),
                "wind_kmh": round(wind, 1),
                "condition": "demo",
            }

        lat, lon = ZONE_COORDS.get(zone, ZONE_COORDS["Central"])
        try:
            r = requests.get(
                "https://api.openweathermap.org/data/2.5/weather",
                params={
                    "lat": lat,
                    "lon": lon,
                    "appid": api_key,
                    "units": "metric",
                },
                timeout=5,
            )
            r.raise_for_status()
            data = r.json()
            rain_mm = float(data.get("rain", {}).get("1h", 0.0))
            wind_ms = float(data.get("wind", {}).get("speed", 0.0))
            wind_kmh = round(wind_ms * 3.6, 1)
            w0 = (data.get("weather") or [{}])[0]
            condition = str(w0.get("main", "unknown"))
            return {
                "rain_mm": round(rain_mm, 2),
                "wind_kmh": wind_kmh,
                "condition": condition,
            }
        except Exception as exc:
            logger.warning("[DisruptionClient] OWM fetch failed for %s: %s", zone, exc)
            return {"rain_mm": 0.0, "wind_kmh": 0.0, "condition": "unknown"}

    async def fetch_weather(self, zone_id: str) -> dict:
        """
        Returns: {"rain_mm": float, "wind_kmh": float, "condition": str}
        Source: OpenWeatherMap current weather API.
        On failure: {"rain_mm": 0, "wind_kmh": 0, "condition": "unknown"}
        """
        zone = _normalize_zone_id(zone_id)
        hit = _cache_get(zone, "fetch_weather")
        if hit is not None:
            return hit
        try:
            data = await asyncio.wait_for(
                asyncio.to_thread(self._sync_fetch_weather_owm, zone),
                timeout=2.5,
            )
        except Exception as exc:
            logger.warning("[DisruptionClient] fetch_weather timeout/error: %s", exc)
            data = {"rain_mm": 0.0, "wind_kmh": 0.0, "condition": "unknown"}
        _cache_set(zone, "fetch_weather", data)
        return data

    def _sync_fetch_govt_alerts(self, zone: str) -> list[dict]:
        """Try NDMA RSS; on failure return MVP mock list."""
        for url in _NDMA_RSS_URLS:
            try:
                r = requests.get(url, timeout=4)
                r.raise_for_status()
                root = ET.fromstring(r.content)
                items = root.findall(".//item")[:8]
                out: list[dict] = []
                for it in items:
                    title_el = it.find("title")
                    title = (title_el.text or "").strip() if title_el is not None else ""
                    tlow = title.lower()
                    sev = "low"
                    if any(
                        x in tlow
                        for x in ("severe", "cyclone", "flood", "extreme", "red")
                    ):
                        sev = "high"
                    elif any(x in tlow for x in ("moderate", "orange", "watch", "alert")):
                        sev = "medium"
                    out.append(
                        {
                            "type": "ndma_rss",
                            "severity": sev,
                            "active": True,
                        }
                    )
                if out:
                    return out[:5]
            except Exception as exc:
                logger.debug("[DisruptionClient] NDMA RSS failed (%s): %s", url, exc)
                continue

        # MVP mock — deterministic flavour by zone
        h = int(hashlib.md5(zone.encode()).hexdigest()[:2], 16)
        return [
            {
                "type": "weather_watch",
                "severity": "medium" if h % 3 == 0 else "low",
                "active": True,
            },
            {
                "type": "advisory",
                "severity": "low",
                "active": bool(h % 2),
            },
        ]

    async def fetch_govt_alerts(self, zone_id: str) -> list[dict]:
        """
        Returns: [{"type": str, "severity": "low"|"medium"|"high", "active": bool}]
        Source: NDMA RSS feed or mock list for MVP.
        On failure: []
        """
        zone = _normalize_zone_id(zone_id)
        hit = _cache_get(zone, "fetch_govt_alerts")
        if hit is not None:
            return hit
        try:
            data = await asyncio.wait_for(
                asyncio.to_thread(self._sync_fetch_govt_alerts, zone),
                timeout=2.5,
            )
        except Exception as exc:
            logger.warning("[DisruptionClient] fetch_govt_alerts: %s", exc)
            data = []
        _cache_set(zone, "fetch_govt_alerts", data)
        return data

    def _scan_news_mock(self, zone: str) -> dict:
        """Keyword scan over MVP headlines; extend with real NewsAPI in production."""
        hits = 0
        top = ""
        pattern = re.compile(
            "|".join(re.escape(k) for k in _NEWS_KEYWORDS),
            re.IGNORECASE,
        )
        for line in _MVP_HEADLINES:
            if pattern.search(line):
                hits += 1
                if not top:
                    top = line
        # Slight zone-specific variation
        if zone == "North" and not top:
            top = "Flood risk discussion for northern suburbs"
            hits = max(hits, 1)
        return {"keyword_hits": hits, "top_headline": top}

    async def fetch_news_signals(self, zone_id: str) -> dict:
        """
        Returns: {"keyword_hits": int, "top_headline": str}
        On failure: {"keyword_hits": 0, "top_headline": ""}
        """
        zone = _normalize_zone_id(zone_id)
        hit = _cache_get(zone, "fetch_news_signals")
        if hit is not None:
            return hit
        try:
            data = await asyncio.wait_for(
                asyncio.to_thread(self._scan_news_mock, zone),
                timeout=2.5,
            )
        except Exception as exc:
            logger.warning("[DisruptionClient] fetch_news_signals: %s", exc)
            data = {"keyword_hits": 0, "top_headline": ""}
        _cache_set(zone, "fetch_news_signals", data)
        return data

    def _mock_social_spike(self, zone: str) -> dict:
        """
        MVP: deterministic spike_score in [0, 1] from zone + time bucket.
        Real deployment: slot in volume from X/Twitter recent-search API,
        Meta Threads insights, or brand monitoring (Brandwatch/Meltwater) —
        normalize post velocity vs 7-day baseline to 0.0–1.0.
        """
        raw = hashlib.sha256(f"{zone}:{int(time.time()) // 3600}".encode()).hexdigest()
        v = int(raw[:8], 16) / 0xFFFFFFFF
        return {"spike_score": round(v, 4)}

    async def fetch_social_signals(self, zone_id: str) -> dict:
        """
        Returns: {"spike_score": float}  # 0.0 to 1.0
        On failure: {"spike_score": 0.0}
        """
        zone = _normalize_zone_id(zone_id)
        hit = _cache_get(zone, "fetch_social_signals")
        if hit is not None:
            return hit
        try:
            data = await asyncio.wait_for(
                asyncio.to_thread(self._mock_social_spike, zone),
                timeout=2.5,
            )
        except Exception as exc:
            logger.warning("[DisruptionClient] fetch_social_signals: %s", exc)
            data = {"spike_score": 0.0}
        _cache_set(zone, "fetch_social_signals", data)
        return data

    async def fetch_all(self, zone_id: str) -> dict:
        """
        Calls all four fetchers in parallel (asyncio.gather), combined wall time
        capped at 3 seconds. Returns dict keyed by method name.

        Cached per zone_id for 300s — when all four slices are warm, gather
        completes immediately.
        """
        zone = _normalize_zone_id(zone_id)
        try:
            w, g, n, s = await asyncio.wait_for(
                asyncio.gather(
                    self.fetch_weather(zone_id),
                    self.fetch_govt_alerts(zone_id),
                    self.fetch_news_signals(zone_id),
                    self.fetch_social_signals(zone_id),
                ),
                timeout=3.0,
            )
        except asyncio.TimeoutError:
            logger.error("[DisruptionClient] fetch_all timed out for zone=%s", zone)
            w = _cache_get(zone, "fetch_weather") or {
                "rain_mm": 0.0,
                "wind_kmh": 0.0,
                "condition": "unknown",
            }
            g = _cache_get(zone, "fetch_govt_alerts")
            if g is None:
                g = []
            n = _cache_get(zone, "fetch_news_signals") or {
                "keyword_hits": 0,
                "top_headline": "",
            }
            s = _cache_get(zone, "fetch_social_signals") or {"spike_score": 0.0}
        return {
            "fetch_weather": w,
            "fetch_govt_alerts": g,
            "fetch_news_signals": n,
            "fetch_social_signals": s,
        }


def invalidate_disruption_cache(zone_id: Optional[str] = None) -> None:
    """Clear disruption cache for one zone or all zones (tests / admin)."""
    if zone_id:
        z = _normalize_zone_id(zone_id)
        _per_method_cache.pop(z, None)
    else:
        _per_method_cache.clear()
