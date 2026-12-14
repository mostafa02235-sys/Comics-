import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

class AppColors {
  static const black = Color(0xFF000000);
  static const surface = Color(0xFF09090E);
  static const surface2 = Color(0xFF13131B);
  static const surface3 = Color(0xFF1C1C27);
  static const accent = Color(0xFF8B6CFF);
  static const accentDeep = Color(0xFF5B3FE0);
  static const accent2 = Color(0xFF22D3EE);
  static const blue = Color(0xFF4F7CFF);
  static const pink = Color(0xFFFF5C9A);
  static const success = Color(0xFF34D399);
  static const warning = Color(0xFFFBBF24);
  static const danger = Color(0xFFFF5470);
  static const text = Color(0xFFF4F4F8);
  static const textDim = Color(0xFF9A9AAE);
  static const textFaint = Color(0xFF6B6B80);
  static const glass = Color(0x14FFFFFF);
  static const glassBorder = Color(0x22FFFFFF);

  static const gradient = LinearGradient(
    colors: [accent, blue, accent2],
    stops: [0, 0.55, 1],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const warmGradient = LinearGradient(
    colors: [pink, accent],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static LinearGradient tinted(Color c) => LinearGradient(
        colors: [c, Color.lerp(c, Colors.white, 0.25)!],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      );
}

ThemeData buildTheme() {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    fontFamily: 'Tajawal',
    scaffoldBackgroundColor: AppColors.black,
    colorScheme: const ColorScheme.dark(
      primary: AppColors.accent,
      secondary: AppColors.accent2,
      surface: AppColors.surface,
      error: AppColors.danger,
      onPrimary: Colors.white,
      onSurface: AppColors.text,
    ),
  );
  final text = base.textTheme.apply(bodyColor: AppColors.text, displayColor: AppColors.text);
  return base.copyWith(
    textTheme: text.copyWith(
      headlineSmall: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.2),
      titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w800),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
          fontFamily: 'Tajawal', fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.text),
    ),
    cardTheme: CardThemeData(
      color: AppColors.surface2,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.surface2,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(26),
          side: const BorderSide(color: AppColors.glassBorder)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      dragHandleColor: AppColors.textFaint,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: AppColors.surface3,
      contentTextStyle: const TextStyle(color: AppColors.text, fontFamily: 'Tajawal'),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.glassBorder)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.glass,
      border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0x14FFFFFF))),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppColors.accent, width: 1.4)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      labelStyle: const TextStyle(color: AppColors.textDim),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.accent,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.w800),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.text,
        side: const BorderSide(color: AppColors.glassBorder),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.w700),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AppColors.surface2,
      selectedColor: AppColors.accent.withValues(alpha: 0.35),
      side: const BorderSide(color: AppColors.glassBorder),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      labelStyle: const TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.w600),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        side: const WidgetStatePropertyAll(BorderSide(color: AppColors.glassBorder)),
        backgroundColor: WidgetStateProperty.resolveWith((s) =>
            s.contains(WidgetState.selected) ? AppColors.accent.withValues(alpha: 0.35) : Colors.transparent),
        textStyle: const WidgetStatePropertyAll(
            TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.w700)),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? AppColors.accent : AppColors.surface3),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: AppColors.accent,
      thumbColor: Colors.white,
      inactiveTrackColor: AppColors.glassBorder,
      trackHeight: 4,
    ),
    dividerTheme: const DividerThemeData(color: AppColors.glassBorder, space: 1),
    listTileTheme: const ListTileThemeData(iconColor: AppColors.textDim),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: AppColors.accent),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
    }),
  );
}

/// Frosted "liquid glass" panel: blurred backdrop, soft gradient fill and a
/// light rim that is brighter at the top, like real glass.
class Glass extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final BorderRadius radius;
  final double blur;
  final Color? tint;
  const Glass({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
    this.radius = const BorderRadius.all(Radius.circular(22)),
    this.blur = 24,
    this.tint,
  });

  @override
  Widget build(BuildContext context) {
    final t = tint ?? Colors.white;
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: CustomPaint(
          foregroundPainter: _RimPainter(radius),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  t.withValues(alpha: 0.11),
                  t.withValues(alpha: 0.04),
                  AppColors.black.withValues(alpha: 0.25),
                ],
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _RimPainter extends CustomPainter {
  final BorderRadius radius;
  _RimPainter(this.radius);
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rr = radius.toRRect(rect).deflate(0.5);
    canvas.drawRRect(
      rr,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x55FFFFFF), Color(0x14FFFFFF), Color(0x0AFFFFFF)],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_RimPainter old) => old.radius != radius;
}

/// Slowly drifting soft colour glows behind the AMOLED black screens.
class AuroraBackground extends StatefulWidget {
  final Widget child;
  final double intensity;
  const AuroraBackground({super.key, required this.child, this.intensity = 1});
  @override
  State<AuroraBackground> createState() => _AuroraBackgroundState();
}

class _AuroraBackgroundState extends State<AuroraBackground> with SingleTickerProviderStateMixin {
  late final AnimationController _a =
      AnimationController(vsync: this, duration: const Duration(seconds: 28))..repeat();

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    return Stack(children: [
      Positioned.fill(
        child: RepaintBoundary(
          child: reduce
              ? CustomPaint(painter: _AuroraPainter(0.2, widget.intensity))
              : AnimatedBuilder(
                  animation: _a,
                  builder: (_, _) =>
                      CustomPaint(painter: _AuroraPainter(_a.value, widget.intensity)),
                ),
        ),
      ),
      Positioned.fill(child: widget.child),
    ]);
  }
}

class _AuroraPainter extends CustomPainter {
  final double t;
  final double k;
  _AuroraPainter(this.t, this.k);
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = AppColors.black);
    final a = t * 2 * math.pi;
    void glow(Color c, double x, double y, double r, double alpha) {
      final center = Offset(size.width * x, size.height * y);
      final radius = size.shortestSide * r;
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(colors: [
            c.withValues(alpha: alpha * k),
            c.withValues(alpha: 0),
          ]).createShader(Rect.fromCircle(center: center, radius: radius)),
      );
    }

    glow(AppColors.accent, 0.15 + 0.08 * math.sin(a), 0.08 + 0.05 * math.cos(a), 0.95, 0.30);
    glow(AppColors.blue, 0.95 + 0.06 * math.cos(a * 1.3), 0.30 + 0.07 * math.sin(a), 0.75, 0.18);
    glow(AppColors.accent2, 0.30 + 0.10 * math.cos(a * 0.7), 1.02 + 0.04 * math.sin(a), 0.85, 0.12);
  }

  @override
  bool shouldRepaint(_AuroraPainter old) => old.t != t || old.k != k;
}

class GradientText extends StatelessWidget {
  final String text;
  final TextStyle style;
  final Gradient gradient;
  const GradientText(this.text,
      {super.key, required this.style, this.gradient = AppColors.gradient});
  @override
  Widget build(BuildContext context) => ShaderMask(
        shaderCallback: (r) => gradient.createShader(r),
        child: Text(text, style: style.copyWith(color: Colors.white)),
      );
}

/// Primary call-to-action with the brand gradient and a soft glow.
class GradientButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final IconData? icon;
  final String label;
  final Gradient gradient;
  final bool compact;
  const GradientButton(
      {super.key,
      required this.onPressed,
      required this.label,
      this.icon,
      this.gradient = AppColors.gradient,
      this.compact = false});

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: enabled ? 1 : 0.45,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: gradient,
          borderRadius: BorderRadius.circular(16),
          boxShadow: enabled
              ? [
                  BoxShadow(
                      color: AppColors.accent.withValues(alpha: 0.35),
                      blurRadius: 18,
                      offset: const Offset(0, 6)),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 11 : 14),
              child: Row(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
                if (icon != null) ...[
                  Icon(icon, size: 20, color: Colors.white),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14.5)),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Small rounded label, e.g. a page stage.
class StatusPill extends StatelessWidget {
  final String label;
  final Color color;
  final IconData? icon;
  const StatusPill({super.key, required this.label, required this.color, this.icon});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
          ],
          Text(label, style: TextStyle(fontSize: 11, color: color, fontWeight: FontWeight.w800)),
        ]),
      );
}

/// Section heading with an optional trailing widget.
class SectionHeader extends StatelessWidget {
  final String title;
  final IconData? icon;
  final Widget? trailing;
  const SectionHeader(this.title, {super.key, this.icon, this.trailing});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 10),
        child: Row(children: [
          if (icon != null) ...[
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                gradient: AppColors.gradient,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, size: 16, color: Colors.white),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(title,
                style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, letterSpacing: 0.1)),
          ),
          ?trailing,
        ]),
      );
}

class ProgressPill extends StatelessWidget {
  final double value;
  final double height;
  const ProgressPill({super.key, required this.value, this.height = 6});
  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: Container(
        height: height,
        color: AppColors.glass,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: AnimatedFractionallySizedBox(
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOutCubic,
            widthFactor: value.clamp(0, 1),
            child: Container(
                decoration: const BoxDecoration(gradient: AppColors.gradient)),
          ),
        ),
      ),
    );
  }
}

/// Circular progress with the percentage in the middle.
class ProgressRing extends StatelessWidget {
  final double value;
  final double size;
  const ProgressRing({super.key, required this.value, this.size = 44});
  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: Stack(alignment: Alignment.center, children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: value.clamp(0, 1)),
            duration: const Duration(milliseconds: 700),
            curve: Curves.easeOutCubic,
            builder: (_, v, _) => CustomPaint(size: Size.square(size), painter: _RingPainter(v)),
          ),
          Text('${(value * 100).round()}%',
              style: TextStyle(fontSize: size * 0.24, fontWeight: FontWeight.w800)),
        ]),
      );
}

class _RingPainter extends CustomPainter {
  final double v;
  _RingPainter(this.v);
  @override
  void paint(Canvas canvas, Size size) {
    final r = (Offset.zero & size).deflate(3);
    canvas.drawArc(
        r,
        0,
        2 * math.pi,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..color = AppColors.glassBorder);
    if (v <= 0) return;
    canvas.drawArc(
        r,
        -math.pi / 2,
        2 * math.pi * v,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round
          ..shader = const SweepGradient(
            colors: [AppColors.accent, AppColors.accent2, AppColors.accent],
          ).createShader(r));
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.v != v;
}

/// Small rounded tool button used in glass toolbars.
class ToolButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;
  const ToolButton(
      {super.key,
      required this.icon,
      required this.tooltip,
      this.onPressed,
      this.active = false});
  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: active ? AppColors.gradient : null,
        ),
        child: IconButton(
          onPressed: onPressed,
          icon: Icon(icon, size: 22),
          color: onPressed == null ? AppColors.textDim.withValues(alpha: 0.4) : Colors.white,
        ),
      ),
    );
  }
}

/// Large tappable tile for a tool (icon, title, one-line description).
class ToolTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Gradient gradient;
  final bool highlight;
  const ToolTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.gradient = AppColors.gradient,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: Material(
        color: highlight ? AppColors.accent.withValues(alpha: 0.16) : AppColors.surface2.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                  color: highlight ? AppColors.accent.withValues(alpha: 0.6) : AppColors.glassBorder),
            ),
            child: Row(children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(gradient: gradient, borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: Colors.white, size: 21),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                  if (subtitle != null)
                    Text(subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: AppColors.textDim, fontSize: 11.5, height: 1.25)),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
