import 'package:flutter/material.dart';

import '../models/models.dart';
import '../utils/currency_formatter.dart';

class CreditCardCapCarousel extends StatefulWidget {
  const CreditCardCapCarousel({
    super.key,
    required this.caps,
    this.showConfiguration = false,
    this.showStatementMetrics = true,
  });

  final List<CreditCardCap> caps;
  final bool showConfiguration;
  final bool showStatementMetrics;

  @override
  State<CreditCardCapCarousel> createState() => _CreditCardCapCarouselState();
}

class _CreditCardCapCarouselState extends State<CreditCardCapCarousel> {
  int _currentPage = 0;

  @override
  void didUpdateWidget(CreditCardCapCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pageKey(_sortedCaps(oldWidget.caps)) !=
        _pageKey(_sortedCaps(widget.caps))) {
      _currentPage = 0;
    }
  }

  String _pageKey(List<CreditCardCap> caps) =>
      caps.map((cap) => '${cap.creditCardId}:${cap.id}').join(',');

  List<CreditCardCap> _sortedCaps(List<CreditCardCap> caps) {
    final entries = caps.asMap().entries.toList()
      ..sort((a, b) {
        final percentage =
            b.value.capPercentage.compareTo(a.value.capPercentage);
        return percentage != 0 ? percentage : a.key.compareTo(b.key);
      });
    return entries.map((entry) => entry.value).toList();
  }

  @override
  Widget build(BuildContext context) {
    final caps = _sortedCaps(widget.caps);
    if (caps.isEmpty) return const SizedBox.shrink();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (caps.length == 1)
          _CreditCardCapOverview(
            cap: caps.first,
            showConfiguration: widget.showConfiguration,
            showStatementMetrics: widget.showStatementMetrics,
          )
        else
          SizedBox(
            height: widget.showConfiguration ? 320 : 220,
            child: PageView.builder(
              key: ValueKey(_pageKey(caps)),
              physics: const BouncingScrollPhysics(),
              itemCount: caps.length,
              onPageChanged: (index) => setState(() => _currentPage = index),
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _CreditCardCapOverview(
                  cap: caps[index],
                  showConfiguration: widget.showConfiguration,
                  showStatementMetrics: widget.showStatementMetrics,
                ),
              ),
            ),
          ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 6,
          runSpacing: 6,
          children: [
            for (var index = 0; index < caps.length; index++)
              Semantics(
                label: 'Cap ${index + 1} of ${caps.length}',
                selected: index == _currentPage,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: index == _currentPage ? 18 : 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: index == _currentPage
                        ? const Color(0xFF2563EB)
                        : const Color(0xFFD1D5DB),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _CreditCardCapOverview extends StatelessWidget {
  const _CreditCardCapOverview({
    required this.cap,
    required this.showConfiguration,
    required this.showStatementMetrics,
  });

  final CreditCardCap cap;
  final bool showConfiguration;
  final bool showStatementMetrics;

  @override
  Widget build(BuildContext context) {
    final rewards = cap.capCurrentAmount;
    final statementSpend = cap.capCurrentSpend;
    final rewardCap = cap.capTotalAmount;
    final remainingAmount = cap.remainingAmount.clamp(0, double.infinity);
    final utilization =
        rewardCap <= 0 ? 0.0 : (rewards / rewardCap).clamp(0.0, 1.0);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
      ),
      child: SingleChildScrollView(
        physics: showConfiguration
            ? const ClampingScrollPhysics()
            : const NeverScrollableScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE0F2FE),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.workspace_premium_outlined,
                      size: 20, color: Color(0xFF0284C7)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(cap.capName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w700)),
                ),
                if (showStatementMetrics)
                  Flexible(
                      child: Text(
                          '${formatINR(statementSpend, decimals: 0)} statement spend',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF2563EB)))),
              ],
            ),
            const SizedBox(height: 16),
            if (showStatementMetrics)
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: utilization,
                  minHeight: 10,
                  backgroundColor: const Color(0xFFE5E7EB),
                  valueColor: const AlwaysStoppedAnimation(Color(0xFF2563EB)),
                ),
              ),
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                final itemWidth = (constraints.maxWidth - 12) / 2;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    _Metric(
                        label: 'Reward cap',
                        amount: rewardCap,
                        color: const Color(0xFF1E293B),
                        width: itemWidth,
                        isCurrency: false),
                    if (showStatementMetrics)
                      _Metric(
                          label: 'Statement spend',
                          amount: statementSpend,
                          color: const Color(0xFF2563EB),
                          width: itemWidth),
                    if (showStatementMetrics)
                      _Metric(
                          label: 'Rewards remaining',
                          amount: remainingAmount.toDouble(),
                          color: const Color(0xFF16A34A),
                          width: itemWidth,
                          isCurrency: false),
                    if (showStatementMetrics)
                      _Metric(
                          label: 'Statement rewards',
                          amount: rewards,
                          color: const Color(0xFFF59E0B),
                          width: itemWidth,
                          isCurrency: false),
                    if (showConfiguration) ...[
                      _Metric(
                        label: 'Cap percentage',
                        amount: cap.capPercentage,
                        color: const Color(0xFF7C3AED),
                        width: itemWidth,
                        isCurrency: false,
                        suffix: '%',
                      ),
                      _Metric(
                        label: 'Reward per amount',
                        amount: cap.rewardPerAmount,
                        color: const Color(0xFF2563EB),
                        width: itemWidth,
                      ),
                    ],
                  ],
                );
              },
            ),
            if (showConfiguration) ...[
              const SizedBox(height: 12),
              Text(
                  cap.isBaseRewardCap
                      ? 'Base reward cap'
                      : 'Multiplier reward cap',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
            ],
            if (!showStatementMetrics) ...[
              const SizedBox(height: 8),
              const Text(
                  'Statement metrics unavailable: no billing cycle configured.',
                  style: TextStyle(fontSize: 12, color: Color(0xFF6B7280))),
            ],
          ],
        ),
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.label,
    required this.amount,
    required this.color,
    required this.width,
    this.isCurrency = true,
    this.suffix = '',
  });

  final String label;
  final double amount;
  final Color color;
  final double width;
  final bool isCurrency;
  final String suffix;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
          const SizedBox(height: 3),
          Text(
              isCurrency
                  ? formatINR(amount, decimals: 0)
                  : '${amount.toStringAsFixed(0)}$suffix',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w700, color: color)),
        ],
      ),
    );
  }
}
