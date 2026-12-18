import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Colours of one theme.
class Palette {
  final Brightness brightness;
  final Color bg, surface, surface2, surface3;
  final Color text, textDim, textFaint;
  final Color border, glass;
  final Color accent, onAccent, info;
  const Palette({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.surface2,
    required this.surface3,
    required this.text,
    required this.textDim,
    required this.textFaint,
    required this.border,
    required this.glass,
    required this.accent,
    required this.onAccent,
    required this.info,
  });

  /// Natural AMOLED black.
  static const dark = Palette(
    brightness: Brightness.dark,
    bg: Color(0xFF000000),
    surface: Color(0xFF0C0C0E),
    surface2: Color(0xFF151517),
    surface3: Color(0xFF222225),
    text: Color(0xFFFFFFFF),
    textDim: Color(0xFFA1A1AA),
    textFaint: Color(0xFF71717A),
    border: Color(0xFF2C2C30),
    glass: Color(0x12FFFFFF),
    accent: Color(0xFFFFFFFF),
    onAccent: Color(0xFF000000),
    info: Color(0xFF60A5FA),
  );

  /// Natural white.
  static const light = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFFFFFFF),
    surface: Color(0xFFFAFAFA),
    surface2: Color(0xFFF4F4F5),
    surface3: Color(0xFFE4E4E7),
    text: Color(0xFF0A0A0A),
    textDim: Color(0xFF52525B),
    textFaint: Color(0xFF9F9FA9),
    border: Color(0xFFE0E0E4),
    glass: Color(0x0A000000),
    accent: Color(0xFF0A0A0A),
    onAccent: Color(0xFFFFFFFF),
    info: Color(0xFF2563EB),
  );
}

/// Colours of the current theme. The app switches the palette when the
/// theme changes (see main.dart), so every screen follows Dark / Light.
class AppColors {
  static Palette _p = Palette.dark;
  static Palette get palette => _p;
  static Brightness get brightness => _p.brightness;
  static void use(Brightness b) => _p = b == Brightness.light ? Palette.light : Palette.dark;

  static Color get black => _p.bg; // page background
  static Color get background => _p.bg;
  static Color get surface => _p.surface;
  static Color get surface2 => _p.surface2;
  static Color get surface3 => _p.surface3;
  static Color get text => _p.text;
  static Color get textDim => _p.textDim;
  static Color get textFaint => _p.textFaint;
  static Color get glass => _p.glass;
  static Color get glassBorder => _p.border;
  static Color get border => _p.border;

  /// Primary actions are plain black-on-white / white-on-black.
  static Color get accent => _p.accent;
  static Color get onAccent => _p.onAccent;
  static Color get accentDeep => _p.accent;

  /// The only colour accent, used sparingly for information.
  static Color get accent2 => _p.info;
  static Color get blue => _p.info;
  static Color get pink => const Color(0xFFE11D48);

  static const success = Color(0xFF16A34A);
  static const warning = Color(0xFFD97706);
  static const danger = Color(0xFFDC2626);

  /// Kept for older call sites: plain, flat fills (no colourful gradients).
  static LinearGradient get gradient => LinearGradient(colors: [_p.accent, _p.accent]);
  static LinearGradient get warmGradient => gradient;
  static LinearGradient tinted(Color c) => LinearGradient(colors: [c, c]);
}

/// Marks every element below [context] for rebuild (after a theme switch,
/// widgets that read [AppColors] directly repaint with the new palette).
void rebuildAll(BuildContext context) {
  void visit(Element e) {
    e.markNeedsBuild();
    e.visitChildren(visit);
  }

  (context as Element).visitChildren(visit);
}

ThemeData buildTheme(Brightness brightness) {
  final p = brightness == Brightness.light ? Palette.light : Palette.dark;
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    fontFamily: 'Tajawal',
    scaffoldBackgroundColor: p.bg,
    colorScheme: ColorScheme(
      brightness: brightness,
      primary: p.accent,
      onPrimary: p.onAccent,
      secondary: p.info,
      onSecondary: Colors.white,
      surface: p.bg,
      onSurface: p.text,
      surfaceContainerLowest: p.bg,
      surfaceContainerLow: p.surface,
      surfaceContainer: p.surface2,
      surfaceContainerHigh: p.surface2,
      surfaceContainerHighest: p.surface3,
      onSurfaceVariant: p.textDim,
      outline: p.border,
      outlineVariant: p.border,
      secondaryContainer: p.surface3,
      onSecondaryContainer: p.text,
      error: AppColors.danger,
      onError: Colors.white,
    ),
  );
  final text = base.textTheme.apply(bodyColor: p.text, displayColor: p.text);
  return base.copyWith(
    textTheme: text.copyWith(
      headlineSmall: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
      titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w800),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      foregroundColor: p.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle:
          TextStyle(fontFamily: 'Tajawal', fontSize: 20, fontWeight: FontWeight.w800, color: p.text),
    ),
    cardTheme: CardThemeData(
      color: p.surface2,
      elevation: 0,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16), side: BorderSide(color: p.border)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20), side: BorderSide(color: p.border)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: p.surface,
      showDragHandle: true,
      dragHandleColor: p.textFaint,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.surface3,
      contentTextStyle: TextStyle(color: p.text, fontFamily: 'Tajawal'),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12), side: BorderSide(color: p.border)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface2,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: p.border)),
      enabledBorder:
          OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: p.border)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: p.text, width: 1.3)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      labelStyle: TextStyle(color: p.textDim),
      helperStyle: TextStyle(color: p.textFaint),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.accent,
        foregroundColor: p.onAccent,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.w800),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: p.text,
        side: BorderSide(color: p.border),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.w700),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: p.text)),
    iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: p.text)),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: p.accent,
      foregroundColor: p.onAccent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.surface2,
      selectedColor: p.surface3,
      side: BorderSide(color: p.border),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      labelStyle: TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.w600, color: p.text),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        side: WidgetStatePropertyAll(BorderSide(color: p.border)),
        backgroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? p.accent : Colors.transparent),
        foregroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? p.onAccent : p.text),
        textStyle: const WidgetStatePropertyAll(TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.w700)),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.onAccent : p.textDim),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent : p.surface3),
      trackOutlineColor: WidgetStatePropertyAll(p.border),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent : Colors.transparent),
      checkColor: WidgetStatePropertyAll(p.onAccent),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: p.accent,
      thumbColor: p.accent,
      inactiveTrackColor: p.surface3,
      trackHeight: 3,
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: p.text,
      unselectedLabelColor: p.textDim,
      indicatorColor: p.text,
      dividerColor: p.border,
    ),
    dividerTheme: DividerThemeData(color: p.border, space: 1),
    listTileTheme: ListTileThemeData(iconColor: p.textDim, textColor: p.text),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: p.accent, linearTrackColor: p.surface3),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
    }),
  );
}

/// A plain surface panel with a subtle border.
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
    this.radius = const BorderRadius.all(Radius.circular(16)),
    this.blur = 0,
    this.tint,
  });

  @override
  Widget build(BuildContext context) => Container(
        padding: padding,
        decoration: BoxDecoration(
          color: AppColors.surface2,
          borderRadius: radius,
          border: Border.all(color: AppColors.border),
        ),
        child: child,
      );
}

/// Plain page background (kept as a wrapper so screens need no changes).
class AuroraBackground extends StatelessWidget {
  final Widget child;
  final double intensity;
  const AuroraBackground({super.key, required this.child, this.intensity = 1});
  @override
  Widget build(BuildContext context) => ColoredBox(color: AppColors.background, child: child);
}

class GradientText extends StatelessWidget {
  final String text;
  final TextStyle style;
  const GradientText(this.text, {super.key, required this.style});
  @override
  Widget build(BuildContext context) => Text(text, style: style.copyWith(color: AppColors.text));
}

/// Primary action: solid black-on-white / white-on-black button.
class GradientButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final IconData? icon;
  final String label;
  final Gradient? gradient;
  final bool compact;
  const GradientButton(
      {super.key, required this.onPressed, required this.label, this.icon, this.gradient, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final style = FilledButton.styleFrom(
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 11 : 14),
      disabledBackgroundColor: AppColors.surface3,
      disabledForegroundColor: AppColors.textFaint,
    );
    final text = Text(label, maxLines: 1, overflow: TextOverflow.ellipsis);
    return icon == null
        ? FilledButton(onPressed: onPressed, style: style, child: text)
        : FilledButton.icon(onPressed: onPressed, style: style, icon: Icon(icon, size: 20), label: text);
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
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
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
        padding: const EdgeInsets.fromLTRB(2, 6, 2, 10),
        child: Row(children: [
          if (icon != null) ...[
            Icon(icon, size: 20, color: AppColors.text),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.text)),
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
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(height),
        child: LinearProgressIndicator(value: value.clamp(0, 1), minHeight: height),
      );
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
          SizedBox(
            width: size,
            height: size,
            child: CircularProgressIndicator(
              value: value.clamp(0, 1),
              strokeWidth: 3.5,
              backgroundColor: AppColors.surface3,
              strokeCap: StrokeCap.round,
            ),
          ),
          Text('${(value * 100).round()}%',
              style: TextStyle(fontSize: math.max(9, size * 0.24), fontWeight: FontWeight.w800)),
        ]),
      );
}

/// Small rounded tool button used in toolbars.
class ToolButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;
  const ToolButton({super.key, required this.icon, required this.tooltip, this.onPressed, this.active = false});
  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: active ? AppColors.accent : null,
          ),
          child: IconButton(
            onPressed: onPressed,
            icon: Icon(icon, size: 22),
            color: active ? AppColors.onAccent : AppColors.text,
            disabledColor: AppColors.textFaint,
          ),
        ),
      );
}

/// Large tappable row for a tool (icon, title, one-line description).
class ToolTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Gradient? gradient;
  final bool highlight;
  const ToolTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.gradient,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: Material(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: highlight ? AppColors.text : AppColors.border),
            ),
            child: Row(children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: highlight ? AppColors.accent : AppColors.surface3,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: highlight ? AppColors.onAccent : AppColors.text, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5, color: AppColors.text)),
                  if (subtitle != null)
                    Text(subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: AppColors.textDim, fontSize: 11.5, height: 1.25)),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Keeps form-like screens at a readable width on desktop windows (centred,
/// at most [maxWidth]); no effect on phones.
class DesktopWidth extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  const DesktopWidth({super.key, required this.child, this.maxWidth = 920});
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: child),
      );
}
