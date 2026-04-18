from flask import Blueprint, jsonify, request
import random, math
import asyncio
from datetime import datetime, timedelta
from app.utils.disruption_client import DisruptionClient
from app.utils.disruption_scorer import DisruptionScorer

demand_bp = Blueprint("demand", __name__, url_prefix="/api/demand")

# Stub demand data — in production replace with real LSTM output
ZONE_DEMAND = {
    "North": {"base_index": 0.72, "peak_hours": [12, 13, 19, 20, 21]},
    "South": {"base_index": 0.58, "peak_hours": [11, 12, 19, 20]},
    "East": {"base_index": 0.65, "peak_hours": [12, 13, 20, 21]},
    "West": {"base_index": 0.48, "peak_hours": [11, 12, 18, 19]},
    "Central": {"base_index": 0.81, "peak_hours": [11, 12, 13, 19, 20, 21]},
}

# Zone configuration for the new endpoint
ZONE_CONFIG = {
    "A": {"name": "Anna Nagar", "letter": "A"},
    "B": {"name": "T Nagar", "letter": "B"},
    "C": {"name": "Adyar", "letter": "C"},
    "D": {"name": "Nungambakkam", "letter": "D"},
}

MAX_ORDERS = 20

# Simple in-memory rate limiting: worker_id -> last_request_time
rate_limit_store = {}

@demand_bp.route("/zone/<zone_name>", methods=["GET"])
def zone_demand(zone_name):
    zone_data = ZONE_DEMAND.get(zone_name, ZONE_DEMAND["Central"])
    from datetime import datetime

    hour = datetime.utcnow().hour + 5  # IST
    is_peak = hour % 24 in zone_data["peak_hours"]
    demand = zone_data["base_index"] * (1.3 if is_peak else 0.85)
    return jsonify(
        {
            "zone": zone_name,
            "demand_index": round(min(demand, 1.0), 2),
            "forecast_label": "High demand" if demand > 0.7 else "Moderate",
            "recommended": demand > 0.65,
            "model": "LSTM-stub-v1",
            "peak_hours": zone_data["peak_hours"],
        }
    )

@demand_bp.route("/zones", methods=["GET"])
def zones_opportunity():
    worker_id = request.args.get("worker_id")
    if not worker_id:
        return jsonify({"error": "worker_id required"}), 400

    # Rate limiting: 1 request per 30 seconds per worker_id
    now = datetime.utcnow()
    last_request = rate_limit_store.get(worker_id)
    if last_request and now - last_request < timedelta(seconds=30):
        return jsonify({"error": "Rate limit exceeded. Try again in 30 seconds."}), 429
    rate_limit_store[worker_id] = now

    client = DisruptionClient()
    scorer = DisruptionScorer()

    zones_data = []
    for zone_id, zone_info in ZONE_CONFIG.items():
        # Fetch disruption signals
        result = asyncio.run(client.fetch_all(zone_id))
        weather = result['fetch_weather']
        govt = result['fetch_govt_alerts']
        news = result['fetch_news_signals']
        social = result['fetch_social_signals']

        # Score disruption
        risk_result = scorer.score(zone_id, weather, govt, news, social)

        # Get demand data (stubbed)
        # In production, replace with real demand logic
        order_count = random.randint(5, MAX_ORDERS)
        boost_inr = random.randint(0, 300)

        # Stub distance and ETA (in production, compute based on worker location)
        distance_km = round(random.uniform(1.0, 10.0), 1)
        eta_min = random.randint(5, 15)

        # Compute opportunity index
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
            "recommended": False  # Will set later
        })

    # Sort by opportunity_index descending
    zones_data.sort(key=lambda x: x["opportunity_index"], reverse=True)

    # Set recommended=True for the top item
    if zones_data:
        zones_data[0]["recommended"] = True

    return jsonify({"zones": zones_data})
