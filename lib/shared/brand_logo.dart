import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The official TWON logo, the one source for every in-app placement.
///
/// Two unchanged copies of the `TWON_Logo` artwork, both on a transparent
/// canvas with the same Nepal blue and crimson accents: [asset] (white wolf,
/// `The_Wolves_of_Nepal.svg`) for dark surfaces and [lightAsset] (navy wolf,
/// `The_Wolves_of_Nepal_Light.svg`) for light ones. The choice follows the
/// theme, so it switches as soon as the theme changes. Neither is ever
/// recoloured or tiled. If the asset cannot load, an empty square holds the
/// space and [semanticLabel] still names the brand.
class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key, this.size = 40, this.onDark, this.semanticLabel});

  static const asset = 'assets/branding/twon-logo.svg';
  static const lightAsset = 'assets/branding/twon-logo-light.svg';

  /// Side of the square.
  final double size;

  /// Whether the surface behind is dark. Defaults to the theme brightness;
  /// pass `true` for a surface that is dark in both themes.
  final bool? onDark;

  /// Spoken name; null when visible text beside the logo already names it.
  final String? semanticLabel;

  @override
  Widget build(BuildContext c) {
    final dark = onDark ?? Theme.of(c).brightness == Brightness.dark;
    final logo = SvgPicture.asset(
      dark ? asset : lightAsset,
      width: size,
      height: size,
      fit: BoxFit.contain,
      excludeFromSemantics: true,
      placeholderBuilder: (_) => SizedBox.square(dimension: size),
      errorBuilder: (_, _, _) => SizedBox.square(dimension: size),
    );
    return semanticLabel == null
        ? ExcludeSemantics(child: logo)
        : Semantics(label: semanticLabel, image: true, child: logo);
  }
}
