import 'package:flutter/material.dart';
import 'add_account_screen.dart';
import 'add_account_details_screen.dart';
import 'add_bank_details_screen.dart';
import 'add_card_details_screen.dart';
import 'add_category_screen.dart';
import 'add_combined_reward_cap_screen.dart';
import 'add_credit_cap_screen.dart';
import 'add_subcategory_screen.dart';
import 'analytics_screen.dart';
import 'backup_schedule_screen.dart';
import 'import_backup_screen.dart';
import 'local_server_screen.dart';
import 'pay_cc_bill_screen.dart';
import 'splitwise_screen.dart';
import 'sync_from_phone_screen.dart';
import 'sync_to_mac_screen.dart';
import 'unaudited_expense_screen.dart';
import 'mcc_code_screen.dart';
import 'mcc_location_screen.dart';
import 'my_bookings_screen.dart';
import 'reward_redemption_setup_screen.dart';
import 'credit_card_details_screen.dart';
import '../utils/platform_support.dart';
import 'recalculate_rewards_screen.dart';

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildTopBar(context),
            const SizedBox(height: 24),
            _buildSectionHeader('Reports'),
            const SizedBox(height: 8),
            _buildOptionTile(
              icon: Icons.insert_chart_outlined_rounded,
              title: 'Analytics',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AnalyticsScreen()),
                );
              },
            ),
            _buildOptionTile(
              icon: Icons.dns_outlined,
              title: 'Local Server',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const LocalServerScreen()),
                );
              },
            ),
            const SizedBox(height: 20),
            _buildSectionHeader('Tracking'),
            const SizedBox(height: 8),
            _buildOptionTile(
              icon: Icons.group_outlined,
              title: 'Splitwise',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const SplitwiseScreen()),
                );
              },
            ),
            _buildOptionTile(
              icon: Icons.pending_actions_outlined,
              title: 'Unaudited Expense',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const UnauditedExpenseScreen()),
                );
              },
            ),
            const SizedBox(height: 20),
            _buildSectionHeader('Accounts & Transfers'),
            const SizedBox(height: 8),
            _buildOptionTile(
              icon: Icons.account_balance_wallet_outlined,
              title: 'Add Account',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AddAccountScreen()),
                );
              },
            ),
            _buildOptionTile(
              icon: Icons.cloud_upload_outlined,
              title: 'Sync Accounts to Catalyst',
              onTap: () => SyncAccountsSheet.show(context),
            ),
            const SizedBox(height: 20),
            _buildSectionHeader('Categories'),
            const SizedBox(height: 8),
            _buildOptionTile(
              icon: Icons.category_outlined,
              title: 'Add Category',
              onTap: () => AddCategorySheet.show(context),
            ),
            _buildOptionTile(
              icon: Icons.subdirectory_arrow_right_rounded,
              title: 'Add Sub Category',
              onTap: () => AddSubCategorySheet.show(context),
            ),
            const SizedBox(height: 20),
            _buildSectionHeader('Credit & Bills'),
            const SizedBox(height: 8),
            _buildOptionTile(
              icon: Icons.credit_card_outlined,
              title: 'Credit Card Details',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const CreditCardDetailsScreen(),
                ),
              ),
            ),
            _buildOptionTile(
              icon: Icons.lock_outline,
              title: 'Secure Card Details',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const SecureCardDetailsScreen(),
                ),
              ),
            ),
            _buildOptionTile(
              icon: Icons.account_balance_outlined,
              title: 'Secure Bank Details',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const SecureBankDetailsScreen(),
                ),
              ),
            ),
            _buildOptionTile(
              icon: Icons.credit_score_outlined,
              title: 'Add Credit Cap',
              onTap: () => AddCreditCapSheet.show(context),
            ),
            _buildOptionTile(
              icon: Icons.join_full_outlined,
              title: 'Add Combined Reward Cap',
              onTap: () => AddCombinedRewardCapSheet.show(context),
            ),
            _buildOptionTile(
              icon: Icons.payment_rounded,
              title: 'Pay CC Bill',
              onTap: () => PayCcBillSheet.show(context),
            ),
            _buildOptionTile(
              icon: Icons.redeem_outlined,
              title: 'Reward Redemption Setup',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const RewardRedemptionSetupScreen(),
                ),
              ),
            ),
            _buildOptionTile(
              icon: Icons.calculate_outlined,
              title: 'Recalculate Rewards',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const RecalculateRewardsScreen(),
                ),
              ),
            ),
            _buildOptionTile(
              icon: Icons.discount_outlined,
              title: 'MCC Codes',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MCCCodeScreen()),
                );
              },
            ),
            _buildOptionTile(
              icon: Icons.place_outlined,
              title: 'MCC Locations',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MCCLocationScreen()),
                );
              },
            ),
            _buildOptionTile(
              icon: Icons.train_outlined,
              title: 'My Bookings',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const MyBookingsScreen()),
                );
              },
            ),
            const SizedBox(height: 20),
            _buildOptionTile(
              icon: Icons.schedule_outlined,
              title: 'Backup Schedule',
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const BackupScheduleScreen(),
                  ),
                );
              },
            ),
            if (PlatformSupport.syncToMac)
              _buildOptionTile(
                icon: Icons.phonelink_rounded,
                title: 'Sync with Mac',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const SyncToMacScreen()),
                ),
              ),
            if (PlatformSupport.syncFromPhone)
              _buildOptionTile(
                icon: Icons.send_to_mobile_rounded,
                title: 'Send to phone',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const SyncFromPhoneScreen(send: true),
                  ),
                ),
              ),
            _buildOptionTile(
              icon: Icons.settings_backup_restore_rounded,
              title: 'Import Backup',
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ImportBackupScreen()),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    return const Center(
      child: Text(
        'More Options',
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: Color(0xFF1E293B),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w600,
        color: Color(0xFF6B7280),
      ),
    );
  }

  Widget _buildOptionTile({
    required IconData icon,
    required String title,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        leading: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: const Color(0xFFF3F4F6),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: const Color(0xFF1E293B), size: 22),
        ),
        title: Text(
          title,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: Color(0xFF1E293B),
          ),
        ),
        trailing: Icon(Icons.chevron_right_rounded,
            color: Colors.grey.shade400, size: 22),
        onTap: onTap,
      ),
    );
  }
}
