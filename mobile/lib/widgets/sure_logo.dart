import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../theme/sure_colors.dart';

/// The Atlantis logomark.
///
/// The mark is drawn in `currentColor`; this widget tints it with the theme's
/// primary text color, so it is black on the light theme and white on the dark
/// one. Use this everywhere the logomark is shown so no caller renders the
/// `currentColor` strokes as the flutter_svg default (black).
class SureLogo extends StatelessWidget {
  const SureLogo({super.key, this.size = 36});

  /// Square edge length in logical pixels.
  final double size;

  @override
  Widget build(BuildContext context) {
    return SvgPicture.asset(
      'assets/images/logomark.svg',
      width: size,
      height: size,
      theme: SvgTheme(
        currentColor: SureColors.of(context).palette.textPrimary,
      ),
    );
  }
}
