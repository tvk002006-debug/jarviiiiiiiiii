import 'package:flutter/foundation.dart';

@immutable
class RadarAlert {
  final String severity; // "None" | "Moderate" | "High"
  final String message;

  const RadarAlert({
    required this.severity,
    required this.message,
  });

  factory RadarAlert.fromJson(Map<String, dynamic> json) {
    return RadarAlert(
      severity: json['severity'] as String,
      message: json['message'] as String,
    );
  }
}

@immutable
class ZoneData {
  final String zoneId;
  final String zoneName;
  final String zoneLetter;
  final String riskLabel;
  final String alertText;
  final String primarySignal;
  final double distanceKm;
  final double riskScore;
  final double opportunityIndex;
  final int etaMin;
  final int orderCount;
  final int boostInr;
  final bool recommended;

  const ZoneData({
    required this.zoneId,
    required this.zoneName,
    required this.zoneLetter,
    required this.distanceKm,
    required this.etaMin,
    required this.orderCount,
    required this.boostInr,
    required this.riskScore,
    required this.riskLabel,
    required this.primarySignal,
    required this.alertText,
    required this.opportunityIndex,
    required this.recommended,
  });

  factory ZoneData.fromJson(Map<String, dynamic> json) {
    return ZoneData(
      zoneId: json['zone_id'] as String,
      zoneName: json['zone_name'] as String,
      zoneLetter: json['zone_letter'] as String,
      distanceKm: (json['distance_km'] as num).toDouble(),
      etaMin: json['eta_min'] as int,
      orderCount: json['order_count'] as int,
      boostInr: json['boost_inr'] as int,
      riskScore: (json['risk_score'] as num).toDouble(),
      riskLabel: json['risk_label'] as String,
      primarySignal: json['primary_signal'] as String,
      alertText: json['alert_text'] as String,
      opportunityIndex: (json['opportunity_index'] as num).toDouble(),
      recommended: json['recommended'] as bool,
    );
  }
}

@immutable
class ClaimPending {
  final double amountInr;
  final String reason;
  final String claimId;

  const ClaimPending({
    required this.amountInr,
    required this.reason,
    required this.claimId,
  });

  factory ClaimPending.fromJson(Map<String, dynamic> json) {
    return ClaimPending(
      amountInr: (json['amount_inr'] as num).toDouble(),
      reason: json['reason'] as String,
      claimId: json['claim_id'] as String,
    );
  }
}

@immutable
class EarningsToday {
  final double earnedInr;
  final double protectedInr;
  final int ridesDone;
  final ClaimPending? claimPending;

  const EarningsToday({
    required this.earnedInr,
    required this.protectedInr,
    required this.ridesDone,
    this.claimPending,
  });

  factory EarningsToday.fromJson(Map<String, dynamic> json) {
    return EarningsToday(
      earnedInr: (json['earned_inr'] as num).toDouble(),
      protectedInr: (json['protected_inr'] as num).toDouble(),
      ridesDone: json['rides_done'] as int,
      claimPending: json['claim_pending'] != null
          ? ClaimPending.fromJson(json['claim_pending'] as Map<String, dynamic>)
          : null,
    );
  }
}

@immutable
class RiderRisk {
  final bool inRiskZone;
  final bool protectionAutoOn;
  final String zoneId;
  final String riskLabel;

  const RiderRisk({
    required this.inRiskZone,
    required this.protectionAutoOn,
    required this.zoneId,
    required this.riskLabel,
  });

  factory RiderRisk.fromJson(Map<String, dynamic> json) {
    return RiderRisk(
      inRiskZone: json['in_risk_zone'] as bool,
      protectionAutoOn: json['protection_auto_on'] as bool,
      zoneId: json['zone_id'] as String,
      riskLabel: json['risk_label'] as String,
    );
  }
}

@immutable
class RadarSummary {
  final RadarAlert alert;
  final List<ZoneData> zones;
  final EarningsToday earningsToday;
  final RiderRisk riderRisk;

  const RadarSummary({
    required this.alert,
    required this.zones,
    required this.earningsToday,
    required this.riderRisk,
  });

  factory RadarSummary.fromJson(Map<String, dynamic> json) {
    return RadarSummary(
      alert: RadarAlert.fromJson(json['alert'] as Map<String, dynamic>),
      zones: (json['zones'] as List<dynamic>)
          .map((e) => ZoneData.fromJson(e as Map<String, dynamic>))
          .toList(),
      earningsToday: EarningsToday.fromJson(json['earnings_today'] as Map<String, dynamic>),
      riderRisk: RiderRisk.fromJson(json['rider_risk'] as Map<String, dynamic>),
    );
  }
}