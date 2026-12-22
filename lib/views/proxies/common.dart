import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

class ProxiesEmptyView extends ConsumerStatefulWidget {
  const ProxiesEmptyView({super.key});

  @override
  ConsumerState<ProxiesEmptyView> createState() => _ProxiesEmptyViewState();
}

class _ProxiesEmptyViewState extends ConsumerState<ProxiesEmptyView> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(initProvider) &&
          ref.read(profilesProvider).isNotEmpty &&
          ref.read(patchClashConfigProvider).mode != Mode.direct) {
        unawaited(
          ref.read(setupActionProvider.notifier).recoverProxiesIfNeeded(),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final hasProfiles = ref.watch(
      profilesProvider.select((state) => state.isNotEmpty),
    );
    final mode = ref.watch(
      patchClashConfigProvider.select((state) => state.mode),
    );
    final coreStatus = ref.watch(coreStatusProvider);
    final isLoading = ref.watch(loadingProvider(LoadingTag.proxies));

    if (isLoading || coreStatus == CoreStatus.connecting) {
      return NullStatus(
        illustration: NullStatusIllustration.proxies,
        label: appLocalizations.loading,
      );
    }

    if (mode == Mode.direct) {
      return NullStatus(
        illustration: NullStatusIllustration.proxies,
        label: appLocalizations.nullTip(appLocalizations.proxies),
        description: appLocalizations.direct,
        action: FilledButton(
          onPressed: () {
            ref.read(setupActionProvider.notifier).changeMode(Mode.rule);
          },
          child: Text(appLocalizations.rule),
        ),
      );
    }

    if (hasProfiles) {
      return NullStatus(
        illustration: NullStatusIllustration.proxies,
        label: appLocalizations.nullTip(appLocalizations.proxies),
        action: FilledButton.icon(
          onPressed: () {
            unawaited(
              ref
                  .read(setupActionProvider.notifier)
                  .recoverProxiesIfNeeded(userInitiated: true),
            );
          },
          icon: const Icon(Icons.refresh),
          label: Text(appLocalizations.restart),
        ),
      );
    }

    return NullStatus(
      illustration: NullStatusIllustration.proxies,
      label: appLocalizations.nullTip(appLocalizations.proxies),
    );
  }
}

double get listHeaderHeight {
  final measure = globalState.measure;
  return 20 + measure.titleMediumHeight + 4 + measure.bodyMediumHeight + 2;
}

double getItemHeight(ProxyCardType proxyCardType) {
  final measure = globalState.measure;
  final baseHeight =
      16 + measure.bodyMediumHeight * 2 + measure.bodySmallHeight + 8 + 4;
  return switch (proxyCardType) {
    ProxyCardType.expand => baseHeight + measure.labelSmallHeight + 6,
    ProxyCardType.shrink => baseHeight,
    ProxyCardType.min => baseHeight - measure.bodyMediumHeight,
  };
}

class GroupOffsets {
  const GroupOffsets(this.groups, this.offsets);

  static const empty = GroupOffsets(<Group>[], <double>[]);

  final List<Group> groups;
  final List<double> offsets;

  bool get isEmpty => offsets.isEmpty;

  double offsetOf(String groupName) {
    final index = groups.indexWhere((group) => group.name == groupName);
    if (index < 0 || index >= offsets.length) {
      return 0;
    }
    return offsets[index];
  }

  Group? groupOf(String groupName) => groups.getGroup(groupName);
}

double getScrollToSelectedOffset({
  required WidgetRef ref,
  required String groupName,
  required List<Proxy> proxies,
  required int columns,
}) {
  final proxyCardType = ref.read(
    proxiesStyleSettingProvider.select((state) => state.cardType),
  );
  final selectedProxyName = ref.read(selectedProxyNameProvider(groupName));
  final findSelectedIndex = proxies.indexWhere(
    (proxy) => proxy.name == selectedProxyName,
  );
  final selectedIndex = findSelectedIndex != -1 ? findSelectedIndex : 0;
  final rows = (selectedIndex / columns).floor();
  return rows * getItemHeight(proxyCardType) + (rows - 1) * 8;
}
