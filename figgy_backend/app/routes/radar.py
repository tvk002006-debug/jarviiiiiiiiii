from flask import Blueprint, request, jsonify
import asyncio
from datetime import datetime, timedelta
from app.routes.telemetry_routes import ZONE_BOUNDARIES
from app.models import db_handler
from app.utils.disruption_client import DisruptionClient
from app.utils.disruption_scorer import DisruptionScorer

radar_bp = Blueprint('radar', __name__)

# Simple in-memory rate limiting
rate_limit_store = {}

@radar_bp.route('/radar/summary', methods=['GET'])
def radar_summary():
    worker_id = request.args.get('worker_id')
    if not worker_id:
        return jsonify({"error": "worker_id required"}), 400

    # Rate limiting
    now = datetime.utcnow()
    last_request = rate_limit_store.get(worker_id)
    if last_request and now - last_request < timedelta(seconds=30):
        return jsonify({"error": "Rate limit exceeded"}), 429
    rate_limit_store[worker_id] = now

    # Get worker data
    worker = db_handler.get_worker(worker_id)
    if not worker:
        return jsonify({"error": "Worker not found"}), 404

    # 1. Get zones data (simulate call to /demand/zones)
    zones_data = get_zones_data(worker_id)

    # 2. Get location data (simulate POST /telemetry/location)
    location_data = get_location_data(worker_id, worker)

    # 3. Earnings today
    today_perf = worker.get('today_performance', {})
    earned_inr = today_perf.get('earnings', 0)
    rides_done = today_perf.get('deliveries', 0)

    # Protected INR (sum of eligible_payout from approved claims today)
    protected_inr = get_protected_inr_today(worker_id)

    # Pending claim
    pending_claim = get_pending_claim(worker_id)

    # Alert
    alert = get_alert(location_data)

    # Rider risk
    rider_risk = {
        "in_risk_zone": location_data.get("in_risk_zone", False),
        "zone_id": location_data.get("zone_id", ""),
        "risk_label": location_data.get("risk_label", ""),
        "protection_auto_on": location_data.get("protection_auto_on", False),
    }

    earnings_today = {
        "earned_inr": earned_inr,
        "rides_done": rides_done,
        "protected_inr": protected_inr,
        "claim_pending": pending_claim,
    }

    return jsonify({
        "alert": alert,
        "zones": zones_data,
        "earnings_today": earnings_today,
        "rider_risk": rider_risk,
    })

def get_zones_data(worker_id: str) -> list:
    # Simulate /demand/zones logic
    from app.routes.demand import ZONE_CONFIG, MAX_ORDERS
    import random

    client = DisruptionClient()
    scorer = DisruptionScorer()
    zones_data = []

    for zone_id, zone_info in ZONE_CONFIG.items():
        result = asyncio.run(client.fetch_all(zone_id))
        weather = result['fetch_weather']
        govt = result['fetch_govt_alerts']
        news = result['fetch_news_signals']
        social = result['fetch_social_signals']
        risk_result = scorer.score(zone_id, weather, govt, news, social)

        order_count = random.randint(5, MAX_ORDERS)
        boost_inr = random.randint(0, 300)
        distance_km = round(random.uniform(1.0, 10.0), 1)
        eta_min = random.randint(5, 15)

        opportunity_index = round(
            (order_count / MAX_ORDERS) * (1 - risk_result.risk_score / 100) * (1 + boost_inr / 500),
            3
        )

        zones_data.append({
            "zone_id": zone_id,
            "zone_name": zone_info["name"],
            "zone_letter": zone_info["letter"],
            "distance_km": distance_km,
            "eta_min": eta_min,
            "order_count": order_count,
            "boost_inr": boost_inr,
            "risk_score": risk_result.risk_score,
            "risk_label": risk_result.risk_label,
            "primary_signal": risk_result.primary_signal,
            "alert_text": risk_result.alert_text,
            "opportunity_index": opportunity_index,
            "recommended": False,
        })

    zones_data.sort(key=lambda x: x["opportunity_index"], reverse=True)
    if zones_data:
        zones_data[0]["recommended"] = True

    return zones_data

def get_location_data(worker_id: str, worker: dict) -> dict:
    # Simulate POST /telemetry/location using last known location
    last_location = worker.get('last_location', {})
    lat = last_location.get('lat')
    lng = last_location.get('lng')
    if not lat or not lng:
        # Default to Anna Nagar
        lat, lng = 13.08, 80.21

    from app.routes.telemetry_routes import get_zone_from_lat_lng, ZONE_BOUNDARIES
    from app.utils.calculations import predict_income_loss
    from app.utils.disruption_client import DisruptionClient
    from app.utils.disruption_scorer import DisruptionScorer

    zone_id = get_zone_from_lat_lng(lat, lng)
    if not zone_id:
        return {"in_risk_zone": False, "zone_id": "", "risk_label": "Safe", "protection_auto_on": False, "primary_signal": "none"}

    client = DisruptionClient()
    scorer = DisruptionScorer()
    result = asyncio.run(client.fetch_all(zone_id))
    weather = result['fetch_weather']
    govt = result['fetch_govt_alerts']
    news = result['fetch_news_signals']
    social = result['fetch_social_signals']
    risk_result = scorer.score(zone_id, weather, govt, news, social)

    in_risk_zone = risk_result.risk_score > 60
    protection_auto_on = worker.get('protection_auto_on', False)

    return {
        "in_risk_zone": in_risk_zone,
        "zone_id": zone_id,
        "risk_label": risk_result.risk_label,
        "protection_auto_on": protection_auto_on,
        "primary_signal": risk_result.primary_signal,
    }

def get_protected_inr_today(worker_id: str) -> float:
    # Sum eligible_payout from approved claims today
    claims = db_handler.get_claims_by_worker(worker_id)
    today = datetime.utcnow().date()
    total = 0.0
    for claim in claims:
        if claim.get('status') == 'paid':
            created_date = datetime.fromisoformat(claim.get('created_at', '').replace('Z', '+00:00')).date()
            if created_date == today:
                total += claim.get('eligible_payout', 0)
    return total

def get_pending_claim(worker_id: str) -> dict | None:
    claims = db_handler.get_claims_by_worker(worker_id)
    for claim in claims:
        if claim.get('status') in ['verifying', 'manual_review']:
            return {
                "amount_inr": claim.get('eligible_payout', 0),
                "reason": claim.get('claim_type', ''),
                "claim_id": claim.get('claim_id', ''),
            }
    return None

def get_alert(location_data: dict) -> dict:
    if location_data.get("in_risk_zone"):
        severity = "High"
        zone_name = ZONE_BOUNDARIES.get(location_data.get("zone_id", ""), {}).get("name", location_data.get("zone_id", ""))
        primary = location_data.get("primary_signal", "disruption")
        message = f"{primary.capitalize()} active in {zone_name}."
    else:
        severity = "None"
        message = "No disruptions detected."
    return {"severity": severity, "message": message}