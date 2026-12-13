/// A live broadcast arrives wrapped as `{event, type, payload}`.
Map<String, dynamic> broadcastData(Map<String, dynamic> received) {
  final inner = received['payload'];
  return inner is Map ? Map<String, dynamic>.from(inner) : received;
}
