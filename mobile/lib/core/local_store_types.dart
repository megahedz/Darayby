/// Shared types for the local store, imported by both the native (sqflite)
/// and the web (localStorage) implementations.
class QueuedWrite {
  QueuedWrite({required this.id, required this.endpoint, required this.params});

  /// Monotonic local id — the row id natively, an array index on the web.
  final int id;
  final String endpoint;
  final Map<String, String> params;

  Map<String, dynamic> toJson() => {
        'id': id,
        'endpoint': endpoint,
        'params': params,
      };

  factory QueuedWrite.fromJson(Map<String, dynamic> json) => QueuedWrite(
        id: (json['id'] as num?)?.toInt() ?? 0,
        endpoint: (json['endpoint'] as String?) ?? '',
        params: ((json['params'] as Map?) ?? const {})
            .map((k, v) => MapEntry(k.toString(), v.toString())),
      );
}
