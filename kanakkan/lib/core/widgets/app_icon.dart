import 'package:hugeicons/hugeicons.dart';
import 'package:material_ui/material_ui.dart';

class AppIcon extends StatelessWidget {
  const AppIcon(this.data, {super.key, this.size = 22, this.color});
  final List<List<dynamic>> data;
  final double size;
  final Color? color;
  @override
  Widget build(BuildContext context) => HugeIcon(
    icon: data,
    size: size,
    color:
        color ??
        IconTheme.of(context).color ??
        Theme.of(context).colorScheme.onSurface,
  );
}

// Persisted keys stay independent of icon package versions.
List<List<dynamic>> categoryIcon(String? key) => switch (key) {
  'shopping_basket' => HugeIcons.strokeRoundedShoppingBasket01,
  'receipt_long' => HugeIcons.strokeRoundedInvoice01,
  'home' => HugeIcons.strokeRoundedHome01,
  'directions_car' => HugeIcons.strokeRoundedBus01,
  'medical_services' => HugeIcons.strokeRoundedMedicine01,
  'restaurant' => HugeIcons.strokeRoundedRestaurant01,
  'local_cafe' => HugeIcons.strokeRoundedTea,
  'shopping_bag' => HugeIcons.strokeRoundedShoppingBag01,
  'movie' => HugeIcons.strokeRoundedFilm01,
  'savings' => HugeIcons.strokeRoundedPiggyBank,
  'payments' => HugeIcons.strokeRoundedWallet01,
  'work' => HugeIcons.strokeRoundedBriefcase01,
  'redeem' => HugeIcons.strokeRoundedGift,
  'attach_money' => HugeIcons.strokeRoundedMoney01,
  _ => HugeIcons.strokeRoundedGridView,
};
