import 'package:flutter/material.dart';

/// Shape choices of Hushavia's own widgets (settings cards, icon tiles, avatars, list lines), carried
/// by the theme so another theme can change them. Without it the standard look is used.
@immutable
class HushLook extends ThemeExtension<HushLook> {
  const HushLook({
    this.roundAvatars = false,
    this.cardRadius = 20,
    this.cardBorder = true,
    this.capsHeaders = true,
    this.roundIcons = false,
    this.listDividers = true,
  });

  final bool roundAvatars; // circle avatars in lists (standard: soft squares)
  final double cardRadius; // settings group cards
  final bool cardBorder; // hairline around settings cards
  final bool capsHeaders; // "YOUR ACCOUNT" (standard) or "Your account"
  final bool roundIcons; // circle icon tiles in settings rows
  final bool listDividers; // hairline between chat list rows

  static const standard = HushLook();
  static const soft = HushLook(roundAvatars: true, cardRadius: 26, cardBorder: false, capsHeaders: false, roundIcons: true, listDividers: false);

  static HushLook of(BuildContext context) => Theme.of(context).extension<HushLook>() ?? standard;

  @override
  HushLook copyWith({bool? roundAvatars, double? cardRadius, bool? cardBorder, bool? capsHeaders, bool? roundIcons, bool? listDividers}) => HushLook(
        roundAvatars: roundAvatars ?? this.roundAvatars,
        cardRadius: cardRadius ?? this.cardRadius,
        cardBorder: cardBorder ?? this.cardBorder,
        capsHeaders: capsHeaders ?? this.capsHeaders,
        roundIcons: roundIcons ?? this.roundIcons,
        listDividers: listDividers ?? this.listDividers,
      );

  @override
  HushLook lerp(ThemeExtension<HushLook>? other, double t) => other is HushLook && t >= 0.5 ? other : this;
}
