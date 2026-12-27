part of '../action.dart';

@Riverpod(keepAlive: true)
class ProfilesAction extends _$ProfilesAction {
  CoreController get _core => ref.read(coreHandlerProvider);

  @override
  void build() {}

  void updateCurrentSelectedMap(String groupName, String proxyName) {
    final currentProfile = ref.read(currentProfileProvider);
    if (currentProfile != null &&
        currentProfile.selectedMap[groupName] != proxyName) {
      final selectedMap = Map<String, String>.from(currentProfile.selectedMap)
        ..[groupName] = proxyName;
      ref
          .read(profilesProvider.notifier)
          .put(currentProfile.copyWith(selectedMap: selectedMap));
    }
  }

  Future<void> deleteProfile(int id) async {
    await ref.read(profilesProvider.notifier).del(id);
    await clearEffect(id);
    final currentProfileId = ref.read(currentProfileIdProvider);
    if (currentProfileId == id) {
      final profiles = ref.read(profilesProvider);
      if (profiles.isNotEmpty) {
        final updateId = profiles.first.id;
        ref.read(currentProfileIdProvider.notifier).value = updateId;
      } else {
        ref.read(currentProfileIdProvider.notifier).value = null;
        unawaited(ref.read(setupActionProvider.notifier).setRunning(false));
      }
    }
  }

  Future<String> validateConfigWithData(String data) async {
    return _core.validateConfigWithData(data);
  }

  Future<void> autoUpdateProfiles() async {
    for (final profile in ref.read(profilesProvider)) {
      if (!profile.autoUpdate) continue;
      final isNotNeedUpdate = profile.lastUpdateDate
          ?.add(profile.autoUpdateDuration)
          .isBeforeNow;
      if (isNotNeedUpdate == false || profile.type == ProfileType.file) {
        continue;
      }
      try {
        await updateProfile(profile);
      } catch (e) {
        commonPrint.log(compactError(e), logLevel: LogLevel.warning);
      }
    }
  }

  void putProfile(Profile profile) {
    ref.read(profilesProvider.notifier).put(profile);
    final currentId = ref.read(currentProfileIdProvider);
    if (currentId == null) {
      ref.read(currentProfileIdProvider.notifier).value = profile.id;
      return;
    }
    if (currentId == profile.id && ref.read(groupsProvider).isEmpty) {
      unawaited(
        ref.read(setupActionProvider.notifier).recoverProxiesIfNeeded(),
      );
    }
  }

  Future<void> updateProfiles() async {
    for (final profile in ref.read(profilesProvider)) {
      if (profile.type == ProfileType.file) continue;
      await updateProfile(profile);
    }
  }

  Future<void> updateProfile(
    Profile profile, {
    bool showLoading = false,
  }) async {
    final operation = showLoading
        ? ref.read(updatingKeysProvider.notifier).start(profile.updatingKey)
        : null;
    try {
      ref.read(profilesProvider.notifier).put(profile);
      final newProfile = await profile.update(
        validate: (path) => _core.validateConfig(path),
        normalize: _normalizeSubscription,
      );
      ref.read(profilesProvider.notifier).put(newProfile);
      if (profile.id == ref.read(currentProfileIdProvider)) {
        ref
            .read(setupActionProvider.notifier)
            .applyProfileDebounce(silence: true);
      }
    } finally {
      if (operation != null) {
        ref
            .read(updatingKeysProvider.notifier)
            .stop(profile.updatingKey, operation);
      }
    }
  }

  Future<void> addProfileFormFile() async {
    final platformFile = await globalState.safeRun(picker.pickerFile);
    if (platformFile == null) return;
    final bytes = await platformFile.readBytes();
    globalState.navigatorKey.currentState?.popUntil((route) => route.isFirst);
    ref.read(currentPageLabelProvider.notifier).toProfiles();
    final profile = await globalState.loadingRun(
      tag: LoadingTag.profiles,
      () async {
        return Profile.normal(
          label: platformFile.name,
        ).saveFile(bytes, validate: (path) => _core.validateConfig(path));
      },
      title: currentAppLocalizations.addProfile,
    );
    if (profile != null) {
      putProfile(profile);
    }
  }

  Future<String?> _normalizeSubscription(String path) async {
    try {
      final converted = await _core.convertSubscription(path);
      return converted.isEmpty ? null : converted;
    } catch (e) {
      commonPrint.log(
        'convertSubscription failed: ${compactError(e)}',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<void> addProfileFromInput(String rawInput) async {
    final payload = parseProfileImportInput(rawInput);
    if (payload == null) {
      throw MessageException(currentAppLocalizations.pleaseUploadValidQrcode);
    }
    if (globalState.navigatorKey.currentState?.canPop() ?? false) {
      globalState.navigatorKey.currentState?.popUntil((route) => route.isFirst);
    }
    ref.read(currentPageLabelProvider.notifier).value = PageLabel.profiles;
    final profile = await globalState.loadingRun(
      tag: LoadingTag.profiles,
      () async {
        switch (payload) {
          case SubscriptionImportPayload():
            return Profile.normal(
              label: payload.label,
              url: payload.url,
            ).update(
              validate: (path) => _core.validateConfig(path),
              normalize: _normalizeSubscription,
            );
          case NodeProfileImportPayload():
            return Profile.normal(label: payload.label).saveFile(
              Uint8List.fromList(utf8.encode(payload.yamlContent)),
              validate: (path) => _core.validateConfig(path),
            );
        }
      },
      title: currentAppLocalizations.addProfile,
    );
    if (profile != null) {
      putProfile(profile);
    }
  }

  Future<void> addProfileFormURL(String url) async {
    await globalState.safeRun(() => addProfileFromInput(url));
  }

  void setProfileAndAutoApply(Profile profile) {
    ref.read(profilesProvider.notifier).put(profile);
    if (profile.id == ref.read(currentProfileIdProvider)) {
      ref.read(setupActionProvider.notifier).applyProfileDebounce();
    }
  }

  Future<void> _importQrImageFile(
    File file, {
    required bool deleteAfterRead,
  }) async {
    try {
      final decoded = (await _core.decodeQrCode(file.path)).trim();
      if (decoded.isEmpty) {
        throw MessageException(currentAppLocalizations.pleaseUploadValidQrcode);
      }
      await addProfileFromInput(decoded);
    } finally {
      if (deleteAfterRead) {
        await file.safeDelete();
      }
    }
  }

  Future<void> addProfileFormQrCode() async {
    final path = await globalState.safeRun(picker.pickerQrImagePath);
    if (path == null || path.isEmpty) return;
    await globalState.safeRun(
      () => _importQrImageFile(File(path), deleteAfterRead: false),
    );
  }

  Future<void> addProfileFromScreenQrCode() async {
    await Future<void>.delayed(const Duration(milliseconds: 180));
    await globalState.safeRun(() async {
      final file = await captureDesktopScreenImage();
      if (file == null) {
        throw MessageException(currentAppLocalizations.pleaseUploadValidQrcode);
      }
      await _importQrImageFile(file, deleteAfterRead: true);
    });
  }

  Future<void> addProfileFromClipboardQrCode() async {
    await globalState.safeRun(() async {
      final source = await readClipboardQrSource();
      if (source == null) {
        throw MessageException(currentAppLocalizations.pleaseUploadValidQrcode);
      }
      final imageFile = source.imageFile;
      if (imageFile != null) {
        await _importQrImageFile(
          imageFile,
          deleteAfterRead: source.deleteAfterRead,
        );
        return;
      }
      final text = source.text;
      if (text == null || text.isEmpty) {
        throw MessageException(currentAppLocalizations.pleaseUploadValidQrcode);
      }
      await addProfileFromInput(text);
    });
  }

  void reorder(List<Profile> profiles) {
    ref.read(profilesProvider.notifier).reorder(profiles);
  }

  Future<void> clearEffect(int profileId) async {
    final profilePath = await appPath.getProfilePath(profileId.toString());
    final profileFile = File(profilePath);
    final isExists = await profileFile.exists();
    if (isExists) {
      await profileFile.safeDelete(recursive: true);
    }
    try {
      final error = await _core.clearEffect(profileId);
      if (error.isNotEmpty) {
        commonPrint.log(error, logLevel: LogLevel.warning);
      }
    } catch (error) {
      commonPrint.log(
        'clearEffect($profileId) failed: $error',
        logLevel: coreFailureLogLevel(error),
      );
    }
  }
}
