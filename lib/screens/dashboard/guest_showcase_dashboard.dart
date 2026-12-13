import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/session_service.dart';
import '../../utils/app_theme.dart';
import '../../widgets/app_logo.dart';
import '../auth/login_screen.dart';
import '../auth/register_screen.dart';

/// Animated visitor/guest showcase dashboard displaying:
/// • Live number of procurement sessions so far
/// • Live number of registered community users so far
/// • Total orders processed & active exchange rate
/// • Compelling benefits and animated CTAs encouraging registration
class GuestShowcaseDashboard extends StatefulWidget {
  final VoidCallback? onBrowseShein;

  const GuestShowcaseDashboard({super.key, this.onBrowseShein});

  @override
  State<GuestShowcaseDashboard> createState() => _GuestShowcaseDashboardState();
}

class _GuestShowcaseDashboardState extends State<GuestShowcaseDashboard>
    with TickerProviderStateMixin {
  late AnimationController _entranceController;
  late AnimationController _pulseController;
  late Animation<double> _heroFade;
  late Animation<Offset> _heroSlide;
  late Animation<double> _pulseScale;

  @override
  void initState() {
    super.initState();
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _heroFade = CurvedAnimation(parent: _entranceController, curve: Curves.easeOut);
    _heroSlide = Tween<Offset>(
      begin: const Offset(0, 0.08),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _entranceController, curve: Curves.easeOutCubic));

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    _pulseScale = Tween<double>(begin: 0.96, end: 1.04).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    _entranceController.forward();
  }

  @override
  void dispose() {
    _entranceController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<SessionService>(
      builder: (context, sessionSrv, _) {
        final totalUsers = sessionSrv.publicTotalUsers;
        final totalSessions = sessionSrv.publicTotalSessions;
        final openSessions = sessionSrv.publicOpenSessions;
        final totalOrders = sessionSrv.publicTotalOrders;
        final active = sessionSrv.activeSession;

        return RefreshIndicator(
          color: AppTheme.sheinCoral,
          onRefresh: () async {
            await Future.wait([
              sessionSrv.loadPublicPlatformStats(),
              sessionSrv.loadSessions(),
            ]);
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 1. Animated Hero Banner
                FadeTransition(
                  opacity: _heroFade,
                  child: SlideTransition(
                    position: _heroSlide,
                    child: Container(
                      padding: const EdgeInsets.all(22),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFF121212), Color(0xFF281822), Color(0xFF1F1F2B)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(24),
                        boxShadow: [
                          BoxShadow(
                            color: AppTheme.sheinCoral.withValues(alpha: 0.18),
                            blurRadius: 22,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const AppLogo(size: 52),
                              ScaleTransition(
                                scale: _pulseScale,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                  decoration: BoxDecoration(
                                    color: openSessions > 0
                                        ? AppTheme.successGreen.withValues(alpha: 0.18)
                                        : AppTheme.sheinCoral.withValues(alpha: 0.2),
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: openSessions > 0 ? AppTheme.successGreen : AppTheme.sheinCoral,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.circle,
                                        size: 8,
                                        color: openSessions > 0 ? AppTheme.successGreen : AppTheme.sheinCoral,
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        openSessions > 0
                                            ? '$openSessions OPEN BATCH NOW'
                                            : 'NEXT BATCH SOON',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                          color: openSessions > 0 ? AppTheme.successGreen : Colors.white,
                                          letterSpacing: 0.6,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          const Text(
                            'Shop SheIn Directly from Malawi',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              fontWeight: FontWeight.w900,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            active != null
                                ? 'Live Batch: ${active.sessionCode} • 1 USD = MWK ${active.exchangeRate.toStringAsFixed(0)}'
                                : 'Browse SheIn styles freely. Register to lock in consolidated freight rates & add items to your cart.',
                            style: const TextStyle(color: Colors.white70, fontSize: 13, height: 1.4),
                          ),
                          const SizedBox(height: 18),
                          Row(
                            children: [
                              Expanded(
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppTheme.sheinCoral,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(vertical: 13),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                  ),
                                  icon: const Icon(Icons.person_add_alt_1, size: 18),
                                  label: const Text('Join Free', style: TextStyle(fontWeight: FontWeight.bold)),
                                  onPressed: () {
                                    Navigator.of(context).push(
                                      MaterialPageRoute(builder: (_) => const RegisterScreen()),
                                    );
                                  },
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    side: const BorderSide(color: Colors.white38),
                                    padding: const EdgeInsets.symmetric(vertical: 13),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                  ),
                                  icon: const Icon(Icons.travel_explore, size: 18),
                                  label: const Text('Browse Shein', style: TextStyle(fontWeight: FontWeight.bold)),
                                  onPressed: widget.onBrowseShein,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 22),

                // 2. Live Animated Platform Statistics
                const Row(
                  children: [
                    Icon(Icons.insights_rounded, size: 18, color: AppTheme.sheinCoral),
                    SizedBox(width: 6),
                    Text(
                      'SheIn Connect Live Community',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: AppTheme.primaryBlack,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                Row(
                  children: [
                    Expanded(
                      child: _AnimatedStatTile(
                        label: 'Sessions Run',
                        targetValue: totalSessions,
                        sublabel: openSessions > 0 ? '$openSessions open now' : 'Batches completed',
                        icon: Icons.layers_outlined,
                        color: Colors.deepPurple,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _AnimatedStatTile(
                        label: 'Active Users',
                        targetValue: totalUsers,
                        sublabel: 'Shoppers joined',
                        icon: Icons.people_outline,
                        color: AppTheme.sheinCoral,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _AnimatedStatTile(
                        label: 'Orders Placed',
                        targetValue: totalOrders,
                        sublabel: 'Tracked orders',
                        icon: Icons.local_shipping_outlined,
                        color: Colors.teal,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 22),

                // 3. Staggered Benefit Cards encouraging registration
                const Text(
                  'Why Register on SheIn Connect?',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.primaryBlack,
                  ),
                ),
                const SizedBox(height: 10),

                _AnimatedBenefitCard(
                  delayMs: 120,
                  icon: Icons.add_shopping_cart,
                  color: AppTheme.sheinCoral,
                  title: '1-Tap Product & Link Capture',
                  description:
                      'Browse inside the app or share any item from the official Shein app—we capture the price, sizes, and link automatically.',
                ),
                _AnimatedBenefitCard(
                  delayMs: 240,
                  icon: Icons.flight_takeoff_rounded,
                  color: Colors.indigo,
                  title: 'Consolidated Malawi Freight',
                  description:
                      'Pool orders into verified procurement sessions to cut international shipping fees and clear customs smoothly.',
                ),
                _AnimatedBenefitCard(
                  delayMs: 360,
                  icon: Icons.account_balance_wallet_outlined,
                  color: Colors.teal,
                  title: 'Pay Locally in MWK',
                  description:
                      'Pay securely via National Bank, Airtel Money, or TNM Mpamba and upload your slip right inside the app.',
                ),
                _AnimatedBenefitCard(
                  delayMs: 480,
                  icon: Icons.notifications_active_outlined,
                  color: Colors.orange.shade700,
                  title: 'Instant Phone Updates',
                  description:
                      'Get live phone notifications when new batches open, when your payment is verified, and when items arrive for pickup.',
                ),

                const SizedBox(height: 18),

                // 4. Sign In / Register Callout Box
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: AppTheme.sheinCoral.withValues(alpha: 0.25)),
                  ),
                  child: Column(
                    children: [
                      const Text(
                        'Ready to Add Items to Your Cart?',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.primaryBlack,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Browsing is always free. Sign in or create an account in seconds to save items to your cart and place orders.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: Colors.grey.shade600, height: 1.4),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute(builder: (_) => const LoginScreen()),
                                );
                              },
                              child: const Text('Sign In'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppTheme.sheinCoral,
                                foregroundColor: Colors.white,
                              ),
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute(builder: (_) => const RegisterScreen()),
                                );
                              },
                              child: const Text('Register Now'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 28),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _AnimatedStatTile extends StatelessWidget {
  final String label;
  final int targetValue;
  final String sublabel;
  final IconData icon;
  final Color color;

  const _AnimatedStatTile({
    required this.label,
    required this.targetValue,
    required this.sublabel,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(height: 8),
          TweenAnimationBuilder<int>(
            tween: IntTween(begin: 0, end: targetValue),
            duration: const Duration(milliseconds: 900),
            curve: Curves.easeOutCubic,
            builder: (context, value, _) {
              return Text(
                '$value',
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  color: AppTheme.primaryBlack,
                ),
              );
            },
          ),
          const SizedBox(height: 2),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppTheme.primaryBlack),
          ),
          Text(
            sublabel,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 9.5, color: Colors.grey.shade600),
          ),
        ],
      ),
    );
  }
}

class _AnimatedBenefitCard extends StatelessWidget {
  final int delayMs;
  final IconData icon;
  final Color color;
  final String title;
  final String description;

  const _AnimatedBenefitCard({
    required this.delayMs,
    required this.icon,
    required this.color,
    required this.title,
    required this.description,
  });

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: Duration(milliseconds: 450 + delayMs),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) {
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1 - t) * 18),
            child: child,
          ),
        );
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.grey.shade200),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.bold,
                      color: AppTheme.primaryBlack,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    description,
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade600, height: 1.35),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
