import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';

enum ConnectivityStatus { online, offline }

class ConnectivityService {
  final _controller = StreamController<ConnectivityStatus>.broadcast();
  Stream<ConnectivityStatus> get statusStream => _controller.stream;
  
  static bool isOffline = false;

  ConnectivityService() {
    // connectivity_plus v6.0.0+ returns a List<ConnectivityResult>
    Connectivity().onConnectivityChanged.listen((List<ConnectivityResult> results) {
      final status = _getStatusFromResults(results);
      isOffline = status == ConnectivityStatus.offline;
      _controller.add(status);
    });
    checkCurrentStatus();
  }

  ConnectivityStatus _getStatusFromResults(List<ConnectivityResult> results) {
    // If ANY result is something other than .none, we consider the user online
    if (results.isEmpty || results.contains(ConnectivityResult.none)) {
      if (results.length > 1) {
        // If there are multiple connections, check if any are active
        final hasActive = results.any((r) => r != ConnectivityResult.none);
        return hasActive ? ConnectivityStatus.online : ConnectivityStatus.offline;
      }
      return ConnectivityStatus.offline;
    }
    return ConnectivityStatus.online;
  }

  Future<ConnectivityStatus> checkCurrentStatus() async {
    final results = await Connectivity().checkConnectivity();
    final status = _getStatusFromResults(results);
    isOffline = status == ConnectivityStatus.offline;
    return status;
  }
}
