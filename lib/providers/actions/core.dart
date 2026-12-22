part of '../action.dart';

@Riverpod(keepAlive: true)
class CoreAction extends _$CoreAction {
  CoreController get _core => ref.read(coreHandlerProvider);

  int _requestedRestartRevision = 0;
  Future<bool>? _restartOperation;
  Future<void>? _startOperation;
  Future<bool>? _ensureOperation;

  @override
  void build() {}

  Future<void> initCore() async {
    final isInit = await _core.isInit;

    final version = ref.read(versionProvider);
    if (!isInit) {
      final res = await _core.init(version);
      commonPrint.log('init result: $res');
    } else {
      await ref.read(proxiesActionProvider.notifier).updateGroups();
    }
  }

  Future<void> startCore() {
    final activeOperation = _startOperation;
    if (activeOperation != null) {
      return activeOperation;
    }
    final operation = _runStartCore();
    _startOperation = operation;
    return operation;
  }

  Future<void> _runStartCore() async {
    try {
      ref.read(coreStatusProvider.notifier).value = CoreStatus.connecting;
      const maxAttempts = 2;
      for (var attempt = 1; attempt <= maxAttempts; attempt++) {
        try {
          final result = await startLifecycle();
          await _applyLifecycleResult(result);
          return;
        } catch (error) {
          commonPrint.log(
            'startCore attempt $attempt failed: $error',
            logLevel: LogLevel.warning,
          );
          if (attempt < maxAttempts) {
            await waitRetryDelay();
            continue;
          }
          ref.read(coreStatusProvider.notifier).value = CoreStatus.disconnected;
          dialogs.showNotifier(error.toString(), level: MessageLevel.error);
        }
      }
    } finally {
      _startOperation = null;
    }
  }

  @protected
  Future<void> waitRetryDelay() {
    return Future<void>.delayed(const Duration(milliseconds: 800));
  }

  Future<bool> ensureCoreReady() {
    if (ref.read(coreStatusProvider) == CoreStatus.connected) {
      return Future<bool>.value(true);
    }
    final activeOperation = _ensureOperation;
    if (activeOperation != null) {
      return activeOperation;
    }
    final operation = _runEnsureCoreReady();
    _ensureOperation = operation;
    return operation;
  }

  Future<bool> _runEnsureCoreReady() async {
    try {
      final restartOperation = _restartOperation;
      if (restartOperation != null) {
        await restartOperation;
      }
      if (ref.read(coreStatusProvider) == CoreStatus.connected) {
        return true;
      }
      await startCore();
      return ref.read(coreStatusProvider) == CoreStatus.connected;
    } catch (error) {
      commonPrint.log(
        'ensureCoreReady failed: $error',
        logLevel: LogLevel.warning,
      );
      return false;
    } finally {
      _ensureOperation = null;
    }
  }

  @protected
  Future<CoreLifecycleResult> startLifecycle() {
    return _core.start();
  }

  @protected
  Future<CoreLifecycleResult> restartLifecycle() {
    return _core.restart();
  }

  // Nothing in lib/ calls CoreController.stop(); only close() (app exit)
  // supersedes a start/restart. statusFirst lets onCrash catch a crash
  // during initCore itself (it early-returns unless status is connected).
  Future<bool> _applyLifecycleResult(
    CoreLifecycleResult result, {
    bool statusFirst = false,
  }) async {
    if (result.outcome == CoreLifecycleOutcome.superseded) {
      return false;
    }
    if (statusFirst) {
      ref.read(coreStatusProvider.notifier).value = CoreStatus.connected;
      await initCore();
    } else {
      await initCore();
      ref.read(coreStatusProvider.notifier).value = CoreStatus.connected;
    }
    return true;
  }

  Future<void> closeConnection(String id) async {
    await _core.closeConnection(id);
  }

  Future<void> closeConnections() async {
    await _core.closeConnections();
  }

  Future<void> requestGc() async {
    await _core.requestGc();
  }

  Future<void> crash() async {
    await _core.crash();
  }

  Future<bool> restartCore() {
    _requestedRestartRevision++;
    final activeOperation = _restartOperation;
    if (activeOperation != null) {
      return activeOperation;
    }

    final operation = _runRestartWorker();
    _restartOperation = operation;
    return operation;
  }

  Future<bool> _runRestartWorker() async {
    try {
      ref.read(coreStatusProvider.notifier).value = CoreStatus.connecting;
      final result = await restartLifecycle();
      if (!await _applyLifecycleResult(result, statusFirst: true)) {
        return false;
      }

      var appliedRevision = 0;
      var applied = true;
      while (appliedRevision < _requestedRestartRevision) {
        final revision = _requestedRestartRevision;
        if (ref.read(isStartProvider)) {
          applied = await ref
              .read(setupActionProvider.notifier)
              .setRunning(true, initialize: true);
        } else {
          applied = await ref
              .read(setupActionProvider.notifier)
              .applyProfile(force: true);
        }
        appliedRevision = revision;
      }
      return applied;
    } catch (_) {
      ref.read(coreStatusProvider.notifier).value = CoreStatus.disconnected;
      rethrow;
    } finally {
      _restartOperation = null;
    }
  }
}
