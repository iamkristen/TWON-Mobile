import 'dart:async';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../chat/chat_outbox.dart';
import '../feed/post_drafts.dart';
import '../../core/api.dart';
import '../../core/models.dart';

enum AuthStatus { starting, signedOut, authenticated, twoFactor }

class AuthState {
  const AuthState({
    this.status = AuthStatus.starting,
    this.user,
    this.busy = false,
    this.error,
    this.challenge,
    this.expired = false,
    this.deletionPendingEmail,
  });
  final AuthStatus status;

  /// Sign-in was refused because this account has a pending deletion request
  /// (`ACCOUNT_DELETION_PENDING`); the email to cancel it with, as on the web.
  final String? deletionPendingEmail;

  /// UX-4 (S10): signed out because the session expired, not by choice.
  final bool expired;
  final Json? user;
  final bool busy;
  final String? error, challenge;
}

class AuthCubit extends Cubit<AuthState> {
  AuthCubit(this.api) : super(const AuthState()) {
    _expired = api.expired.stream.listen(
      (_) => emit(const AuthState(status: AuthStatus.signedOut, expired: true)),
    );
  }
  final DioRepository api;
  late final StreamSubscription<void> _expired;
  String get userId => entityId(state.user);
  Future<void> bootstrap() async {
    try {
      await api.restore();
      if (api.session == null) {
        emit(const AuthState(status: AuthStatus.signedOut));
        return;
      }
      emit(
        AuthState(
          status: AuthStatus.authenticated,
          user: asJson(api.session!['user']),
        ),
      );
      final account = entityId(api.session!['user']);
      if (account.isNotEmpty) await ChatOutbox.shared.keepOnly(account);
      // POST-4E: another account's post drafts are not kept on this device.
      if (account.isNotEmpty) await PostDrafts.shared.keepOnly(account);
      await refreshProfile();
    } catch (error) {
      emit(AuthState(status: AuthStatus.signedOut, error: error.toString()));
    }
  }

  Future<void> refreshProfile() async {
    try {
      final user = asJson(await api.request('users/me'));
      if (api.session == null) return;
      await api.saveSession({...api.session!, 'user': user});
      emit(AuthState(status: AuthStatus.authenticated, user: user));
    } catch (error) {
      if (api.session != null) {
        emit(
          AuthState(
            status: AuthStatus.authenticated,
            user: state.user,
            error: error.toString(),
          ),
        );
      }
    }
  }

  Future<void> login(String email, String password) async {
    if (state.busy) return;
    emit(const AuthState(status: AuthStatus.signedOut, busy: true));
    try {
      final result = asJson(
        await api.request(
          'auth/login',
          method: 'POST',
          body: {'email': email.trim(), 'password': password},
          authenticated: false,
        ),
      );
      if (result['requiresTwoFactor'] == true) {
        emit(
          AuthState(
            status: AuthStatus.twoFactor,
            challenge: result['tempToken'] as String,
          ),
        );
        return;
      }
      await accept(result);
    } catch (error) {
      emit(
        AuthState(
          status: AuthStatus.signedOut,
          error: error.toString(),
          deletionPendingEmail:
              error is AppFailure && error.code == 'ACCOUNT_DELETION_PENDING'
              ? email.trim()
              : null,
        ),
      );
    }
  }

  Future<void> completeTwoFactor(String code) async {
    final challenge = state.challenge;
    if (challenge == null || state.busy) return;
    emit(
      AuthState(status: AuthStatus.twoFactor, challenge: challenge, busy: true),
    );
    try {
      await accept(
        asJson(
          await api.request(
            'auth/2fa/complete',
            method: 'POST',
            body: {'tempToken': challenge, 'token': code.trim()},
            authenticated: false,
          ),
        ),
      );
    } catch (error) {
      // SEC-009: too many attempts or an already-used step: sign in again.
      if (error is AppFailure && error.code == 'TWO_FACTOR_SESSION_EXPIRED') {
        emit(
          AuthState(
            status: AuthStatus.signedOut,
            error: 'That verification step expired. Sign in again.',
          ),
        );
        return;
      }
      emit(
        AuthState(
          status: AuthStatus.twoFactor,
          challenge: challenge,
          error: error.toString(),
        ),
      );
    }
  }

  Future<void> accept(Json result) async {
    await api.saveSession(result);
    emit(
      AuthState(status: AuthStatus.authenticated, user: asJson(result['user'])),
    );
    // CHAT-5: another account's waiting messages are not kept on this device.
    await ChatOutbox.shared.keepOnly(entityId(result['user']));
    await PostDrafts.shared.keepOnly(entityId(result['user']));
    await refreshProfile();
  }

  /// CHAT-5: run while the session is still valid (push device removal).
  final beforeSignOut = <Future<void> Function()>[];

  Future<void> logout() async {
    for (final run in beforeSignOut) {
      await run().catchError((_) {});
    }
    try {
      await api.request(
        'auth/logout',
        method: 'POST',
        body: {'refreshToken': api.session?['refreshToken']},
      );
    } catch (_) {
      /* Local sign-out must always be possible. */
    }
    await api.clearSession();
    // CHAT-5: nothing typed by this account stays queued on the device.
    await ChatOutbox.shared.clear();
    // POST-4E: no post draft stays on the device after signing out.
    await PostDrafts.shared.clear();
    emit(const AuthState(status: AuthStatus.signedOut));
  }

  void cancelChallenge() => emit(const AuthState(status: AuthStatus.signedOut));

  /// After the deletion request is cancelled, the refused sign-in no longer applies.
  void clearDeletionPending() {
    if (state.deletionPendingEmail != null) {
      emit(const AuthState(status: AuthStatus.signedOut));
    }
  }
  @override
  Future<void> close() async {
    await _expired.cancel();
    return super.close();
  }
}
