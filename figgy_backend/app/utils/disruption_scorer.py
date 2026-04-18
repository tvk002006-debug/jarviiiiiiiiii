from dataclasses import dataclass

@dataclass
class ZoneRiskResult:
    zone_id: str
    risk_score: float        # 0–100
    risk_label: str          # "Safe" | "Caution" | "Avoid"
    confidence: float        # 0.0–1.0
    primary_signal: str      # dominant signal e.g. "rain" | "protest" | "none"
    alert_text: str          # e.g. "Rain active in T Nagar · Zone C is clear"

class DisruptionScorer:
    WEIGHTS = {"weather": 0.35, "govt": 0.30, "news": 0.25, "social": 0.10}
    THRESHOLDS = {"safe": 30, "caution": 65}  # below 30=Safe, 30-65=Caution, above=Avoid

    def score(self, zone_id: str, weather: dict, govt: list, news: dict, social: dict) -> ZoneRiskResult:
        # Compute sub-scores (0–100 each):
        weather_score, weather_fallback = self._compute_weather_score(weather)
        govt_score, govt_fallback = self._compute_govt_score(govt)
        news_score, news_fallback = self._compute_news_score(news)
        social_score, social_fallback = self._compute_social_score(social)

        # weighted contributions
        contributions = {
            "weather": self.WEIGHTS["weather"] * weather_score,
            "govt": self.WEIGHTS["govt"] * govt_score,
            "news": self.WEIGHTS["news"] * news_score,
            "social": self.WEIGHTS["social"] * social_score,
        }

        # weighted_total
        weighted_total = sum(contributions.values())

        # primary_signal
        primary_signal = max(contributions, key=contributions.get)
        if weighted_total == 0:
            primary_signal = "none"

        # risk_score
        risk_score = min(max(weighted_total, 0), 100)

        # risk_label
        if risk_score < self.THRESHOLDS["safe"]:
            risk_label = "Safe"
        elif risk_score < self.THRESHOLDS["caution"]:
            risk_label = "Caution"
        else:
            risk_label = "Avoid"

        # confidence
        fallback_count = sum([weather_fallback, govt_fallback, news_fallback, social_fallback])
        confidence = 1.0 - (fallback_count / 4)

        # alert_text
        if primary_signal == "none":
            alert_text = f"No disruptions detected in {zone_id}"
        else:
            alert_text = f"{primary_signal.capitalize()} active in {zone_id}"

        return ZoneRiskResult(
            zone_id=zone_id,
            risk_score=risk_score,
            risk_label=risk_label,
            confidence=confidence,
            primary_signal=primary_signal,
            alert_text=alert_text,
        )

    def _compute_weather_score(self, weather: dict) -> tuple[float, bool]:
        fallback = False
        try:
            rain_mm = weather.get('rain_mm', 0)
            wind_kmh = weather.get('wind_kmh', 0)

            if rain_mm > 10:
                score = 80
            elif rain_mm >= 5:
                score = 50
            else:
                score = 20

            if wind_kmh > 60:
                score += 20

            score = min(score, 100)
        except:
            score = 0
            fallback = True
        return score, fallback

    def _compute_govt_score(self, govt: list) -> tuple[float, bool]:
        fallback = False
        try:
            max_level = 0
            for alert in govt:
                if alert.get('active', False):
                    level = alert.get('level', 'low').lower()
                    if level == 'high':
                        max_level = max(max_level, 3)
                    elif level == 'medium':
                        max_level = max(max_level, 2)
                    elif level == 'low':
                        max_level = max(max_level, 1)

            if max_level == 3:
                score = 90
            elif max_level == 2:
                score = 60
            elif max_level == 1:
                score = 30
            else:
                score = 0
        except:
            score = 0
            fallback = True
        return score, fallback

    def _compute_news_score(self, news: dict) -> tuple[float, bool]:
        fallback = False
        try:
            keyword_hits = news.get('keyword_hits', 0)
            if keyword_hits >= 3:
                score = 80
            elif keyword_hits >= 1:
                score = 45
            else:
                score = 0
        except:
            score = 0
            fallback = True
        return score, fallback

    def _compute_social_score(self, social: dict) -> tuple[float, bool]:
        fallback = False
        try:
            spike_score = social.get('spike_score', 0)
            score = spike_score * 100
            score = min(max(score, 0), 100)
        except:
            score = 0
            fallback = True
        return score, fallback

# NOTE: In phase 2, replace news_score calculation with output from
# a fine-tuned transformer (e.g. DistilBERT on Indian disruption headlines).
# The scorer interface (inputs/outputs) stays identical — only the
# news_score line changes.