import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import '../models/models.dart';
import '../services/direct_sql_service.dart';
import '../utils/currency_formatter.dart';
import '../widgets/booking_widgets.dart';
import '../widgets/greeting_header.dart';
import 'irctc_booking_date_screen.dart';
import 'my_bookings_screen.dart';
import 'reminders_screen.dart';

/// Shown after the splash on a normal app launch: a card with the net worth,
/// then on to the home screen.
///
/// Net worth = bank balances + investment current value - credit card dues.
class NetWorthScreen extends StatefulWidget {
  const NetWorthScreen({super.key});

  @override
  State<NetWorthScreen> createState() => _NetWorthScreenState();
}

class _NetWorthScreenState extends State<NetWorthScreen> {
  bool _loading = true;
  String? _error;
  double _bankTotal = 0;
  double _investmentTotal = 0;
  double _creditCardDues = 0;

  double get _netWorth => _bankTotal + _investmentTotal - _creditCardDues;

  // Amounts stay hidden until the phone's lock (fingerprint / face / PIN)
  // is passed. Resets every time this screen is created (app launch).
  final LocalAuthentication _localAuth = LocalAuthentication();
  bool _unlocked = false;
  bool _authenticating = false;

  bool _ticketsLoading = true;
  String? _ticketsError;
  List<IrctcBooking> _upcomingTickets = [];

  @override
  void initState() {
    super.initState();
    _load();
    _loadTickets();
  }

  Future<void> _loadTickets() async {
    try {
      final all = await DirectSqlService.getIrctcBookings();
      final now = DateTime.now();
      final far = DateTime(9999);
      final upcoming = all.where((b) => b.isUpcoming(now)).toList()
        ..sort((a, b) => (a.startsAt ?? far).compareTo(b.startsAt ?? far));
      if (!mounted) return;
      setState(() {
        _upcomingTickets = upcoming;
        _ticketsError = null;
        _ticketsLoading = false;
      });
    } catch (e) {
      debugPrint('[NetWorthScreen] getIrctcBookings failed: $e');
      if (!mounted) return;
      setState(() {
        _ticketsError = 'Could not load tickets';
        _ticketsLoading = false;
      });
    }
  }

  Future<void> _openBookings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const MyBookingsScreen()),
    );
    _loadTickets();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ActiveAccountsResult accounts =
          await DirectSqlService.getAllActiveAccounts();
      if (!mounted) return;
      setState(() {
        _bankTotal =
            accounts.bankAccounts.fold(0.0, (sum, a) => sum + a.balance);
        _investmentTotal = accounts.investmentAccounts
            .fold(0.0, (sum, a) => sum + a.currentValue);
        _creditCardDues = accounts.creditCardAccounts
            .fold(0.0, (sum, a) => sum + a.usedAmount.abs());
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load net worth';
        _loading = false;
      });
    }
  }

  // Pushed (not replaced) so Back returns to Net Worth.
  void _goHome() => Navigator.of(context).pushNamed('/home');

  /// First tap asks for the phone's lock (fingerprint / face / PIN) and
  /// reveals the amounts; once revealed, a tap opens the home screen.
  Future<void> _onCardTap() async {
    if (_unlocked) {
      _goHome();
    } else {
      await _unlock();
    }
  }

  /// "Open Finance App" button: unlock first if needed, then go home.
  Future<void> _onOpenFinanceApp() async {
    if (_unlocked || await _unlock()) _goHome();
  }

  /// Shows the phone's lock prompt. Returns true when the user passed it.
  Future<bool> _unlock() async {
    if (_authenticating) return false;
    _authenticating = true;
    try {
      final ok = await _localAuth.authenticate(
        localizedReason: 'Unlock to view your net worth',
        // false = allow the device PIN / pattern / password as well.
        biometricOnly: false,
        persistAcrossBackgrounding: true,
      );
      if (!ok || !mounted) return false;
      setState(() => _unlocked = true);
      return true;
    } on LocalAuthException catch (e) {
      if (!mounted) return false;
      switch (e.code) {
        case LocalAuthExceptionCode.userCanceled:
        case LocalAuthExceptionCode.systemCanceled:
          break;
        case LocalAuthExceptionCode.noCredentialsSet:
          _showMessage('Set a screen lock on your phone to unlock this card');
        case LocalAuthExceptionCode.temporaryLockout:
        case LocalAuthExceptionCode.biometricLockout:
          _showMessage('Too many attempts. Try again later');
        default:
          _showMessage('Could not unlock: ${e.code.name}');
      }
      return false;
    } catch (e) {
      debugPrint('[NetWorthScreen] authenticate failed: $e');
      if (mounted) _showMessage('Could not unlock');
      return false;
    } finally {
      _authenticating = false;
    }
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Real value when unlocked, dots otherwise.
  String _money(double value, {String prefix = ''}) =>
      _unlocked ? '$prefix${formatINR(value, decimals: 0)}' : '₹ ••••••';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F8),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const GreetingHeader(),
              const SizedBox(height: 24),
              GestureDetector(
                onTap: _onCardTap,
                child: SizedBox(
                  height: MediaQuery.of(context).size.height * 0.4,
                  child: _buildCard(),
                ),
              ),
              const SizedBox(height: 16),
              _buildTicketsSection(),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    _buildToolTile(
                      icon: Icons.event_available_outlined,
                      label: 'IRCTC Booking\nDate',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const IrctcBookingDateScreen(),
                        ),
                      ),
                    ),
                    _buildToolTile(
                      icon: Icons.notifications_active_outlined,
                      label: 'Reminders',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const RemindersScreen(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _unlocked
                    ? 'Tap the card to continue'
                    : 'Tap the card to unlock',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Colors.grey.shade500),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          // Same red shade as the Credit Card page of the home account card.
          colors: [
            Color(0xFF3B0D0D),
            Color(0xFF6C1A1A),
            Color(0xFFB82D2D),
            Color(0xFFF93B3B),
          ],
          stops: [0.0, 0.3, 0.6, 1.0],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Text(
                  'Net Worth',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: _onOpenFinanceApp,
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: Colors.white.withValues(alpha: 0.15),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
                icon: Icon(
                  _unlocked ? Icons.lock_open_rounded : Icons.lock_rounded,
                  size: 16,
                ),
                label: const Text(
                  'Open Finance App',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Expanded(child: _buildCardBody()),
        ],
      ),
    );
  }

  Widget _buildCardBody() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, style: const TextStyle(color: Colors.white)),
            TextButton(
              onPressed: _load,
              child: const Text('Retry', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
    }

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              _money(_netWorth),
              style: const TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Total assets minus credit card dues',
            style: TextStyle(
              fontSize: 12,
              color: Colors.white.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(height: 20),
          _row(Icons.account_balance, 'Bank balance',
              _money(_bankTotal)),
          _divider(),
          _row(Icons.trending_up, 'Investments',
              _money(_investmentTotal)),
          _divider(),
          _row(Icons.credit_card, 'Credit card dues',
              _money(_creditCardDues, prefix: '- ')),
        ],
      ),
    );
  }

  Widget _row(IconData icon, String label, String value) {
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: Colors.white, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
      ],
    );
  }

  Widget _divider() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Divider(
          height: 1,
          thickness: 1,
          color: Colors.white.withValues(alpha: 0.12),
        ),
      );

  /// Rectangle card: left half = number of upcoming tickets,
  /// right half = the next journey.
  Widget _buildTicketsSection() {
    final next = _upcomingTickets.isEmpty ? null : _upcomingTickets.first;

    Widget rightHalf;
    if (_ticketsLoading) {
      rightHalf = const Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    } else if (_ticketsError != null) {
      rightHalf = Center(
        child: Text(_ticketsError!,
            style: const TextStyle(color: BookingColors.muted)),
      );
    } else if (next == null) {
      rightHalf = const Center(
        child: Text('No upcoming journeys',
            style: TextStyle(color: BookingColors.muted)),
      );
    } else {
      rightHalf = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            next.trainTitle.isEmpty ? 'PNR ${next.pnr}' : next.trainTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: BookingColors.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            formatBookingDate(next.startsAt),
            style: const TextStyle(fontSize: 12, color: BookingColors.muted),
          ),
          const SizedBox(height: 10),
          BookingRoute(
            booking: next,
            stationSize: 15,
            center: BookingSeatStatus(passenger: next.headlinePassenger),
          ),
          const SizedBox(height: 10),
          ChartStatusLabel(chartPrepared: next.chartPrepared),
        ],
      );
    }

    return GestureDetector(
      onTap: _openBookings,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: BookingColors.border),
        ),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 92,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.train_outlined,
                        color: BookingColors.primary, size: 26),
                    const SizedBox(height: 6),
                    Text(
                      _ticketsLoading ? '-' : '${_upcomingTickets.length}',
                      style: const TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w800,
                        color: BookingColors.primaryDark,
                      ),
                    ),
                    const Text(
                      'Upcoming\ntickets',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        color: BookingColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
              const VerticalDivider(
                width: 24,
                thickness: 1,
                color: BookingColors.border,
              ),
              Expanded(child: rightHalf),
            ],
          ),
        ),
      ),
    );
  }

  /// Square shortcut tile for a tool.
  Widget _buildToolTile({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          width: 104,
          height: 104,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: BookingColors.border),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFFB82D2D).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: const Color(0xFFB82D2D), size: 22),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: BookingColors.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
