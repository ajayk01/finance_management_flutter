import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import '../main.dart';
import '../models/models.dart';
import '../screens/add_booking_screen.dart';
import '../screens/add_transaction_screen.dart';
import '../screens/my_bookings_screen.dart';
import '../utils/platform_support.dart';
import 'api_service.dart';
import 'direct_sql_service.dart';
import 'expense_notification.dart';
import 'irctc_booking_notification.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  debugPrint('[FCM] Background message received');
  debugPrint('[FCM] Title: ${message.notification?.title}');
  debugPrint('[FCM] Body: ${message.notification?.body}');
  debugPrint('[FCM] Data: ${message.data}');
  await NotificationService.instance.setupLocalNotifications();
  // The system already shows the "Add Transaction" push while in background.
  if (await NotificationService.instance.saveExpense(message)) return;
  await NotificationService.instance.showNotification(message);
  if (message.data['type'] == IrctcBookingNotification.bookedType) {
    // Background isolate: .env (DB credentials) is not loaded here yet.
    if (!dotenv.isInitialized) await dotenv.load();
    await NotificationService.instance.saveIrctcBooking(message.data);
  }
}

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  // Lazy: throws when Firebase is not initialized, as on desktop.
  late final FirebaseMessaging _messaging = FirebaseMessaging.instance;
  final FlutterLocalNotificationsPlugin _localNotifications =
      FlutterLocalNotificationsPlugin();

  bool _isInitialized = false;
  bool _navigationReady = false;
  Map<String, dynamic>? _pendingRemoteNotificationData;
  Map<String, dynamic>? _pendingLocalNotificationData;

  Future<void> initialize() async {
    if (_isInitialized || !PlatformSupport.notifications) return;

    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

    await _requestPermission();
    await setupLocalNotifications();
    await _checkLaunchNotification();
    await _setupMessageHandlers();  // IMPORTANT: Await this to ensure getInitialMessage completes

    final token = await _messaging.getToken();
    debugPrint('FCM Token: $token');

    if (token != null) {
      await _registerTokenWithServer(token);
    }

    // Listen for token refresh
    _messaging.onTokenRefresh.listen((newToken) {
      debugPrint('FCM Token refreshed: $newToken');
      _registerTokenWithServer(newToken);
    });

    _isInitialized = true;
  }

  /// Register or update the FCM token on the backend
  Future<void> _registerTokenWithServer(String token) async {
    try {
      final deviceName = _getDeviceName();
      final uri = Uri.parse('${ApiService.baseUrl}/fcm-tokens');
      final response = await http.post(
        uri,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'deviceName': deviceName,
          'token': token,
        }),
      );
      if (response.statusCode == 200 || response.statusCode == 201) {
        debugPrint('[FCM] Token registered for device: $deviceName');
      } else {
        debugPrint('[FCM] Failed to register token: ${response.statusCode} ${response.body}');
      }
    } catch (e) {
      debugPrint('[FCM] Error registering token: $e');
    }
  }

  String _getDeviceName() {
    if (Platform.isAndroid) return 'Android Device';
    if (Platform.isIOS) return 'iOS Device';
    if (Platform.isMacOS) return 'macOS Device';
    return 'Unknown Device';
  }

  Future<void> _requestPermission() async {
    final settings = await _messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
      provisional: false,
    );
    debugPrint('Notification permission: ${settings.authorizationStatus}');
  }

  Future<void> setupLocalNotifications() async {
    const androidSettings =
        AndroidInitializationSettings('@drawable/ic_notification');
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    const settings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );
    await _localNotifications.initialize(
      settings,
      onDidReceiveNotificationResponse: _onNotificationTap,
    );

    // Create Android notification channel
    const channel = AndroidNotificationChannel(
      'high_importance_channel',
      'High Importance Notifications',
      description: 'This channel is used for important notifications.',
      importance: Importance.high,
    );
    await _localNotifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
  }

  /// Check if the app was launched by tapping a local notification (cold start)
  Future<void> _checkLaunchNotification() async {
    final launchDetails =
        await _localNotifications.getNotificationAppLaunchDetails();
    if (launchDetails != null &&
        launchDetails.didNotificationLaunchApp &&
        launchDetails.notificationResponse != null) {
      final payload = launchDetails.notificationResponse!.payload;
      if (payload != null) {
        final data = jsonDecode(payload) as Map<String, dynamic>;
        debugPrint('[FCM] App launched from local notification with data: $data');
        _pendingLocalNotificationData = data;
      }
    }
  }

  Future<void> _setupMessageHandlers() async {
    // Foreground messages
    FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
      debugPrint('[FCM] Foreground message received');
      debugPrint('[FCM] Title: ${message.notification?.title}');
      debugPrint('[FCM] Body: ${message.notification?.body}');
      debugPrint('[FCM] Data: ${message.data}');
      await saveExpense(message);
      showNotification(message);
      if (message.data['type'] == IrctcBookingNotification.bookedType) {
        saveIrctcBooking(message.data);
      }
    });

    // When app is opened from a notification (background state)
    FirebaseMessaging.onMessageOpenedApp.listen(_handleNotificationTap);

    // When app is opened from a terminated state via notification (MUST BE AWAITED)
    final message = await _messaging.getInitialMessage();
    if (message != null) {
      debugPrint('[FCM] Initial message from terminated state: ${message.data}');
      // Store and process after app navigation stack is ready.
      _pendingRemoteNotificationData = _dataOf(message);
    }
  }

  Future<void> showNotification(RemoteMessage message) async {
    final notification = message.notification;
    if (notification == null) return;

    await _localNotifications.show(
      notification.hashCode,
      notification.title,
      notification.body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'high_importance_channel',
          'High Importance Notifications',
          channelDescription:
              'This channel is used for important notifications.',
          importance: Importance.high,
          priority: Priority.high,
          icon: '@drawable/ic_notification',
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
        ),
      ),
      payload: jsonEncode(_dataOf(message)),
    );
  }

  /// The push data plus the message id, which stops one expense push from
  /// being saved twice (on arrival and again on tap).
  static Map<String, dynamic> _dataOf(RemoteMessage message) => {
        ...message.data,
        if (message.messageId != null)
          ExpenseNotification.messageIdKey: message.messageId,
      };

  /// Adds the expense of a push that has no transaction id. Posts nothing:
  /// tapping the "Add Transaction" push opens the saved expense, or saves it
  /// then if that failed here. Returns whether [message] is an expense push.
  Future<bool> saveExpense(RemoteMessage message) async {
    final data = _dataOf(message);
    if (ExpenseNotification.parse(data) == null) return false;
    try {
      await ExpenseNotification.save(data);
    } catch (e) {
      debugPrint('[Expense] Failed to save expense push: $e');
    }
    return true;
  }

  /// Saves a booked-ticket push to the DB and, when it was new, posts a
  /// "details added" notification that opens the booking on tap.
  Future<void> saveIrctcBooking(Map<String, dynamic> data) async {
    try {
      final booking = await IrctcBookingNotification.saveIfNew(data);
      if (booking == null) return;
      await _localNotifications.show(
        booking.pnr.hashCode,
        'IRCTC booking details added',
        'PNR ${booking.pnr} · ${booking.trainTitle} saved to My Bookings. '
            'Tap to add the purpose.',
        const NotificationDetails(
          android: AndroidNotificationDetails(
            'high_importance_channel',
            'High Importance Notifications',
            channelDescription:
                'This channel is used for important notifications.',
            importance: Importance.high,
            priority: Priority.high,
            icon: '@drawable/ic_notification',
          ),
          iOS: DarwinNotificationDetails(
            presentAlert: true,
            presentBadge: true,
            presentSound: true,
          ),
        ),
        payload: jsonEncode({
          'type': IrctcBookingNotification.addedType,
          'pnr': booking.pnr,
        }),
      );
    } catch (e) {
      debugPrint('[IRCTC] Failed to save booking push: $e');
    }
  }

  void _onNotificationTap(NotificationResponse response) {
    final payload = response.payload;
    if (payload != null) {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      debugPrint('Notification tapped with data: $data');
      _handleNotificationData(data, isLocalNotification: true);
    }
  }

  bool hasPendingNotification() {
    return _pendingLocalNotificationData != null || _pendingRemoteNotificationData != null;
  }

  /// The screen to open beneath a pending notification's target: bookings
  /// live under Net Worth, transactions under Home.
  String get pendingStartRoute {
    final data = _pendingRemoteNotificationData ?? _pendingLocalNotificationData;
    return data != null && IrctcBookingNotification.isBookingData(data)
        ? '/networth'
        : '/home';
  }

  void markNavigationReady() {
    _navigationReady = true;
    debugPrint('[FCM] Navigation ready. Processing pending notifications...');
    processPendingNotifications();
  }

  bool _canNavigateNow() {
    final nav = navigatorKey.currentState;
    return _navigationReady && nav != null && nav.overlay?.context != null;
  }

  void _handleNotificationData(
    Map<String, dynamic> data, {
    required bool isLocalNotification,
  }) {
    if (!_canNavigateNow()) {
      if (isLocalNotification) {
        _pendingLocalNotificationData = data;
      } else {
        _pendingRemoteNotificationData = data;
      }
      return;
    }
    _routeNotificationData(data);
  }

  void _routeNotificationData(Map<String, dynamic> data) {
    if (data['type'] == IrctcBookingNotification.journeyType) {
      navigatorKey.currentState?.push(
        MaterialPageRoute(builder: (_) => const MyBookingsScreen()),
      );
      return;
    }
    // Checked first: IRCTC pushes carry an IRCTC `transactionId`, which is
    // not an expense transaction.
    if (IrctcBookingNotification.isBookingData(data)) {
      final pnr = data['pnr']?.toString();
      if (pnr != null && pnr.isNotEmpty) _navigateToBooking(pnr, data: data);
      return;
    }
    final tnxId = ExpenseNotification.transactionId(data);
    if (tnxId != null) {
      _navigateToTransaction(tnxId);
      return;
    }
    final expense = ExpenseNotification.parse(data);
    if (expense != null) _openExpense(expense, data);
  }

  /// Opens the transaction saved for an expense push, saving it first if that
  /// did not happen on arrival. Without a known account, opens a new expense
  /// filled from the push so the user can choose one.
  Future<void> _openExpense(
    ExpenseNotification expense,
    Map<String, dynamic> data,
  ) async {
    int? id;
    try {
      id = await ExpenseNotification.save(data);
    } catch (e) {
      debugPrint('[Expense] Failed to save expense push on tap: $e');
    }
    if (id != null) {
      _navigateToTransaction('$id');
      return;
    }
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    nav.push(MaterialPageRoute(
      builder: (_) => AddTransactionScreen(
        prefill: TransactionModel(
          id: '',
          date: DateTime.now().toIso8601String(),
          description: expense.description,
          amount: expense.amount,
          type: 'expense',
        ),
      ),
    ));
    final context = nav.overlay?.context;
    if (context == null) return;
    final last4 = expense.accountLast4;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Not saved yet: '
          '${last4 == null ? 'the account' : 'account XX$last4'} could not be '
          'matched. Choose the account and save.'),
      duration: const Duration(seconds: 8),
    ));
  }

  /// Called after the navigator is ready to process any pending notifications
  void processPendingNotifications() {
    final remoteData = _pendingRemoteNotificationData;
    final localData = _pendingLocalNotificationData;
    _pendingRemoteNotificationData = null;
    _pendingLocalNotificationData = null;

    if (!_canNavigateNow()) {
      _pendingRemoteNotificationData = remoteData;
      _pendingLocalNotificationData = localData;
      return;
    }

    if (remoteData != null) {
      _routeNotificationData(remoteData);
    }
    if (localData != null &&
        (remoteData == null || jsonEncode(localData) != jsonEncode(remoteData))) {
      _routeNotificationData(localData);
    }
  }

  void _handleNotificationTap(RemoteMessage message) {
    debugPrint('Notification opened app with data: ${message.data}');
    _handleNotificationData(
      _dataOf(message),
      isLocalNotification: false,
    );
  }

  /// Opens the saved booking for [pnr] with the Purpose field focused. When
  /// it was never saved, opens a new booking filled from the push [data].
  Future<void> _navigateToBooking(
    String pnr, {
    Map<String, dynamic>? data,
  }) async {
    final nav = navigatorKey.currentState;
    final context = nav?.overlay?.context;
    if (nav == null || context == null) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    String? error;
    IrctcBooking? booking;
    // On a cold start or after resume the DB socket may need (re)opening, so
    // allow one retry before giving up.
    for (var attempt = 1; attempt <= 2 && booking == null; attempt++) {
      try {
        debugPrint('[IRCTC] Loading booking $pnr (attempt $attempt)');
        booking = await DirectSqlService.getIrctcBookingByPnr(pnr)
            .timeout(const Duration(seconds: 15));
        if (booking == null) {
          error = 'Booking $pnr not found';
          break;
        }
      } catch (e) {
        debugPrint('[IRCTC] Loading booking $pnr failed: $e');
        error = 'Failed to load booking $pnr';
      }
    }
    if (!nav.mounted) return;
    nav.pop(); // loader
    final prefill = data == null ? null : IrctcBookingNotification.parse(data);
    if (booking != null) {
      debugPrint('[IRCTC] Opening booking $pnr');
      nav.push(MaterialPageRoute(
        builder: (_) => AddBookingScreen(booking: booking, focusPurpose: true),
      ));
    } else if (error == 'Booking $pnr not found' && prefill != null) {
      // Never saved: let the user review and save it from the push data.
      final reason = IrctcBookingNotification.skipReason(data!) ??
          'saving it in the background failed';
      debugPrint('[IRCTC] PNR $pnr not in DB ($reason); opening prefilled');
      nav.push(MaterialPageRoute(
        builder: (_) => AddBookingScreen(prefill: prefill, focusPurpose: true),
      ));
      final freshContext = nav.overlay?.context;
      if (freshContext != null) {
        ScaffoldMessenger.of(freshContext).showSnackBar(SnackBar(
          content: Text('PNR $pnr was not saved automatically: $reason. '
              'Review and tap Save Booking.'),
          duration: const Duration(seconds: 8),
        ));
      }
    } else {
      final freshContext = nav.overlay?.context;
      if (freshContext != null) {
        ScaffoldMessenger.of(freshContext).showSnackBar(SnackBar(
          content: Text(error!),
          duration: const Duration(seconds: 8),
          action: SnackBarAction(
            label: 'Retry',
            onPressed: () => _navigateToBooking(pnr, data: data),
          ),
        ));
      }
    }
  }

  void _navigateToTransaction(String tnxId) async {
    final nav = navigatorKey.currentState;
    if (nav == null) {
      debugPrint('[FCM] Navigator not available for transaction $tnxId');
      return;
    }
    final context = nav.overlay?.context;
    if (context == null) {
      debugPrint('[FCM] Context not available for transaction $tnxId');
      return;
    }

    debugPrint('[FCM] Fetching transaction $tnxId...');
    
    // Show loader
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    try {
      // Add timeout to prevent infinite loading
      final tx = await DirectSqlService.getTransactionById(tnxId).timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          throw TimeoutException('Failed to fetch transaction data within 10 seconds');
        },
      );
      if (tx == null) {
        throw StateError('Transaction not found');
      }
      
      // Check if context still exists before dismissing
      if (nav.mounted) {
        // Dismiss loader
        nav.pop();
        nav.push(
          MaterialPageRoute(
            builder: (_) => AddTransactionScreen(prefill: tx, isEdit: true, fromNotification: true),
          ),
        );
        debugPrint('[FCM] Successfully navigated to transaction $tnxId');
      }
    } on TimeoutException catch (e) {
      debugPrint('[FCM] Transaction fetch timeout for $tnxId: $e');
      if (nav.mounted) {
        nav.pop();  // Dismiss loader
        // Show error message with fresh context
        final freshContext = nav.overlay?.context;
        if (freshContext != null) {
          ScaffoldMessenger.of(freshContext).showSnackBar(
            const SnackBar(content: Text('Failed to load transaction. Please try again.')),
          );
        }
      }
    } catch (e) {
      debugPrint('[FCM] Failed to fetch transaction $tnxId: $e');
      if (nav.mounted) {
        nav.pop();  // Dismiss loader
        // Show error message with fresh context
        final freshContext = nav.overlay?.context;
        if (freshContext != null) {
          ScaffoldMessenger.of(freshContext).showSnackBar(
            SnackBar(content: Text('Error: ${e.toString()}')),
          );
        }
      }
    }
  }

}
