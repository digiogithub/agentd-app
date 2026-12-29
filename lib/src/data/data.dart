// Real repositories: transport (SSH) + agentd + mux + provision wired behind
// the contracts the UI consumes.

import '../core/contracts.dart';
import '../provision/provision.dart';
import '../team/device_key.dart';
import '../team/device_key_channel.dart';
import '../transport/transport.dart';
import 'agentd_clients.dart';
import 'board_repository.dart';
import 'devices_repository.dart';
import 'host_store.dart';
import 'hosts_repository.dart';
import 'mail_repository.dart';
import 'push_repository.dart';
import 'sessions_repository.dart';
import 'team_repository.dart';
import 'watch_repository.dart';

export 'agentd_clients.dart';
export 'app_lock_repository.dart';
export 'authorized_keys.dart';
export 'board_repository.dart';
export 'devices_repository.dart';
export 'host_store.dart';
export 'hosts_repository.dart';
export 'mail_repository.dart';
export 'push_repository.dart';
export 'sessions_repository.dart';
export 'shell_session.dart';
export 'team_repository.dart';
export 'watch_repository.dart';

/// Everything the app needs, built once at start.
class AppData {
  AppData({required this.hosts, required this.sessions, required this.mail, required this.board, required this.devices, required this.team, required this.watch, required this.push, required this.provision, required this.hostKeyPrompts, required this.clients, required this.power});

  /// Production wiring: secure storage for keys, shared_preferences for
  /// hosts and trusted host keys, dartssh2 connections.
  factory AppData.create({HostStore? store, KeyStore? keys, HostKeyStore? hostKeys, DeviceKeyPort? deviceKey}) {
    final prompts = HostKeyPrompts();
    const provision = DefaultProvisionService();
    final hosts = SshHostsRepository.ssh(
      store: store ?? PrefsHostStore(),
      keys: keys ?? SecureKeyStore(),
      hostKeys: hostKeys ?? PrefsHostKeyStore(),
      provision: provision,
      prompts: prompts,
    );
    final clients = AgentdClients(hosts);
    final power = PowerControl();
    return AppData(
      hosts: hosts,
      sessions: LiveSessionsRepository(hosts: hosts, clients: clients, power: power),
      mail: AgentdMailRepository(clients: clients, power: power),
      board: LiveBoardRepository(hosts: hosts, clients: clients, power: power),
      devices: AgentdDevicesRepository(hosts: hosts, clients: clients),
      // The hardware device key (Android Keystore / Secure Enclave) that
      // signs team approvals and roster updates.
      team: AgentdTeamRepository(clients: clients, key: deviceKey ?? ChannelDeviceKey()),
      watch: AgentdWatchRepository(hosts: hosts, clients: clients),
      push: AgentdPushRepository(clients: clients),
      provision: provision,
      hostKeyPrompts: prompts,
      clients: clients,
      power: power,
    );
  }

  final HostsRepository hosts;
  final SessionsRepository sessions;
  final MailRepository mail;
  final BoardRepository board;
  final DevicesRepository devices;
  final TeamRepository team;
  final WatchRepository watch;
  final PushRepository push;
  final ProvisionService provision;
  final HostKeyPrompts hostKeyPrompts;
  final AgentdClients clients;

  /// Battery saver level read by the repositories (set from the settings).
  final PowerControl power;
}
