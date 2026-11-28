import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:firebase_core/firebase_core.dart';
import '../services/backup_scheduler_service.dart';
import '../services/api_service.dart';
import '../services/notification_service.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    try {
      // Load environment variables (required first)
      await dotenv.load();
      await BackupSchedulerService.instance.ensureSchedule();

      await _initFirebase();
      await _initNotifications();

      // Start auth in background, but we'll wait for it if needed
      final authFuture = _initAuth();

      if (mounted) {
        // Give notification service a brief moment to load pending notification data
        await Future.delayed(const Duration(milliseconds: 500));
        
        // Re-check mounted after async gap
        if (!mounted) return;
        
        // Check if there's a pending notification from cold start
        final hasPendingNotification = NotificationService.instance.hasPendingNotification();
        debugPrint('[SplashScreen] Pending notification check: $hasPendingNotification');
        
        if (hasPendingNotification) {
          // IMPORTANT: Wait for auth to complete before processing notification
          debugPrint('[SplashScreen] Waiting for auth before processing notification...');
          await authFuture;
          
          // CRITICAL: Replace splash screen with home first to prevent coming back to splash
          // This ensures navigation stack is [HomeScreen, AddTransactionScreen, ...]
          // instead of [SplashScreen, AddTransactionScreen, ...] which would loop
          debugPrint('[SplashScreen] Replacing splash with home before transaction navigation...');
          // Net Worth is always the root so Back never exits from a
          // deeper screen; transactions open over Home on top of it.
          if (mounted) {
            final nav = Navigator.of(context);
            nav.pushReplacementNamed('/networth');
            final start = NotificationService.instance.pendingStartRoute;
            if (start != '/networth') nav.pushNamed(start);
          }
          // Now navigate to transaction on top of home
          WidgetsBinding.instance.addPostFrameCallback((_) {
            NotificationService.instance.markNavigationReady();
          });
        } else {
          // No pending notification, go to home screen normally
          // Auth continues in background
          debugPrint('[SplashScreen] No pending notification, showing net worth...');
          if (mounted) {
            Navigator.of(context).pushReplacementNamed('/networth');
          }
          WidgetsBinding.instance.addPostFrameCallback((_) {
            NotificationService.instance.markNavigationReady();
          });
          // Let auth finish in background
          unawaited(authFuture);
        }
      }
    } catch (e) {
      debugPrint('Initialization error: $e');
      // Still navigate even if initialization fails
      if (mounted) {
        Navigator.of(context).pushReplacementNamed('/networth');
      }
    }
  }

  Future<void> _initFirebase() async {
    try {
      await Firebase.initializeApp();
      debugPrint('Firebase initialized');
    } catch (e) {
      debugPrint('Firebase init failed: $e');
    }
  }

  Future<void> _initNotifications() async {
    try {
      await NotificationService.instance.initialize();
      debugPrint('Notifications initialized');
    } catch (e) {
      debugPrint('Notifications init failed: $e');
    }
  }

  Future<void> _initAuth() async {
    try {
      final api = ApiService();
      await api.loadCookie();
      debugPrint('Cookie loaded');

      bool isLoggedIn = false;
      try {
        final session = await api.checkSession();
        isLoggedIn = session['isLoggedIn'] == true;
        debugPrint('Session checked: isLoggedIn=$isLoggedIn');
      } catch (e) {
        debugPrint('Session check failed: $e');
      }

      // Only login if not already logged in
      if (!isLoggedIn) {
        try {
          await api.login('Ajay', '1q2w3e4r5t-');
          debugPrint('Auto-login successful');
        } catch (e) {
          debugPrint('Auto-login failed: $e');
        }
      }
    } catch (e) {
      debugPrint('Auth init error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1A1A6C),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Logo or App Icon
            Container(
              width: 100,
              height: 100,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.2),
                    blurRadius: 20,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: const Icon(
                Icons.trending_up,
                size: 50,
                color: Color(0xFF1A1A6C),
              ),
            ),
            const SizedBox(height: 32),
            const Text(
              'Finance App',
              style: TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Loading your data...',
              style: TextStyle(
                fontSize: 14,
                color: Colors.white.withOpacity(0.7),
              ),
            ),
            const SizedBox(height: 32),
            SizedBox(
              width: 40,
              height: 40,
              child: CircularProgressIndicator(
                valueColor: AlwaysStoppedAnimation<Color>(
                  Colors.white.withOpacity(0.8),
                ),
                strokeWidth: 3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
