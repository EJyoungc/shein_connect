import 'package:flutter/material.dart';
import '../utils/app_theme.dart';

/// Shared SheIn Connect logo badge matching the splash screen icon:
/// a rounded white badge with a subtle coral glow, dark shopping bag outline,
/// and coral accent dot.
class AppLogo extends StatelessWidget {
  final double size;

  const AppLogo({super.key, this.size = 100});

  @override
  Widget build(BuildContext context) {
    final radius = size * 0.28;
    final iconSize = size * 0.52;
    final dotSize = size * 0.12;
    final dotOffset = size * 0.22;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: AppTheme.sheinCoral.withValues(alpha: 0.18),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: AppTheme.sheinCoral.withValues(alpha: 0.35),
            blurRadius: size * 0.25,
            spreadRadius: size * 0.02,
            offset: Offset(0, size * 0.08),
          ),
        ],
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(
            Icons.shopping_bag_outlined,
            size: iconSize,
            color: AppTheme.primaryBlack,
          ),
          Positioned(
            top: dotOffset,
            right: dotOffset,
            child: Container(
              width: dotSize,
              height: dotSize,
              decoration: const BoxDecoration(
                color: AppTheme.sheinCoral,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
