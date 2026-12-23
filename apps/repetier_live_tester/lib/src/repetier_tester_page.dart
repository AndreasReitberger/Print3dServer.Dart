import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:print3d_server_core/print3d_server_core.dart';
import 'package:print3d_server_repetier/print3d_server_repetier.dart';
import 'package:repetier_live_tester/src/mjpeg_stream.dart';
import 'package:repetier_live_tester/src/settings_store.dart';
import 'package:repetier_live_tester/src/temperature_history.dart';
import 'package:url_launcher/url_launcher.dart';

class RepetierTesterPage extends StatefulWidget {
  const RepetierTesterPage({super.key, this.settingsStore});

  final TesterSettingsStore? settingsStore;

  @override
  State<RepetierTesterPage> createState() => _RepetierTesterPageState();
}

class _RepetierTesterPageState extends State<RepetierTesterPage> {
  late final TesterSettingsStore _settings =
      widget.settingsStore ?? SettingsStore();
  final _urlController = TextEditingController();
  final _apiKeyController = TextEditingController();

  RepetierClient? _client;
  ServerInfo? _serverInfo;
  List<RemotePrinter> _printers = [];
  String? _selectedPrinterId;
  final Map<String, PrinterStatus> _statuses = {};
  final Map<String, StreamSubscription<PrinterStatus>> _statusSubscriptions =
      {};
  final Map<String, TemperatureHistory> _temperatureHistories = {};

  List<RemoteFile> _files = [];
  List<RepetierHistoryEntry> _history = [];
  List<RepetierHistorySummary> _historySummary = [];
  List<RepetierQueuedJob> _queue = [];
  List<RepetierMessage> _messages = [];
  List<RepetierExternalCommand> _externalCommands = [];
  List<RepetierWebCall> _webCalls = [];
  List<RepetierGpioPin> _gpioPins = [];
  List<RepetierScript> _scripts = [];
  List<Webcam> _webcams = [];
  RepetierDiskSpace? _diskSpace;
  final Map<String, String> _sectionErrors = {};

  bool _rememberApiKey = true;
  bool _connecting = false;
  bool _refreshing = false;
  String? _connectionError;
  String? _liveError;
  var _disposed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreSettings());
  }

  Future<void> _restoreSettings() async {
    try {
      final saved = await _settings.read();
      if (_disposed) return;
      setState(() {
        _urlController.text = saved.url ?? '';
        _apiKeyController.text = saved.apiKey ?? '';
        _rememberApiKey = saved.apiKey != null || saved.url == null;
      });
    } on Object catch (error) {
      if (_disposed) return;
      setState(() {
        _connectionError =
            'Could not load saved settings: ${_safeError(error)}';
      });
    }
  }

  Future<void> _connect() async {
    if (_connecting || _refreshing) return;
    final uri = Uri.tryParse(_urlController.text.trim());
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !{'http', 'https'}.contains(uri.scheme)) {
      setState(() {
        _connectionError =
            'Enter a server URL using http:// or https://, without '
            'credentials, a query, or a fragment.';
      });
      return;
    }
    if (uri.scheme == 'http') {
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Connect without encryption?'),
          content: const Text(
            'HTTP sends the API key without TLS. Repetier WebSocket '
            'authentication and webcam URLs also put the key in their URLs. '
            'Network observers and server/proxy logs may capture it. '
            'Continue only on a trusted network.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Continue'),
            ),
          ],
        ),
      );
      if (approved != true || !mounted) return;
    }
    final apiKey = _apiKeyController.text.trim();
    if (apiKey.isEmpty) {
      setState(() => _connectionError = 'Enter the Repetier API key.');
      return;
    }

    setState(() {
      _connecting = true;
      _connectionError = null;
    });

    final candidate = RepetierClient(
      ServerConnection(
        id: 'repetier-live-tester',
        type: PrintServerType.repetier,
        name: 'Repetier Server',
        baseUri: uri,
        authKind: PrintServerAuthKind.apiKey,
      ),
      PrintServerCredentials(apiKey: apiKey),
      timeout: const Duration(seconds: 12),
    );
    try {
      final info = await candidate.testConnection();
      final printers = await candidate.printers();
      if (printers.isEmpty) {
        throw StateError('The Repetier server returned no printers.');
      }

      await _stopLiveSubscriptions();
      final previous = _client;
      _client = candidate;
      _serverInfo = info;
      _printers = printers;
      _selectedPrinterId =
          printers.any((printer) => printer.id == _selectedPrinterId)
          ? _selectedPrinterId
          : printers.first.id;
      _statuses.clear();
      _temperatureHistories.clear();
      _sectionErrors.clear();
      _liveError = null;
      await previous?.close();
      if (mounted) setState(() {});

      await _persistSettings(uri.toString(), apiKey);
      _listenForLiveStatus(candidate, printers);
      await _refreshSelectedPrinter();
    } on Object catch (error) {
      if (!identical(_client, candidate)) {
        await candidate.close();
      }
      if (!_disposed) {
        setState(() => _connectionError = _safeError(error, apiKey: apiKey));
      }
    } finally {
      if (!_disposed) setState(() => _connecting = false);
    }
  }

  Future<void> _persistSettings(String url, String apiKey) async {
    try {
      await _settings.saveUrl(url);
      if (_rememberApiKey) {
        await _settings.saveApiKey(apiKey);
      } else {
        await _settings.forgetApiKey();
      }
    } on Object catch (error) {
      if (_disposed) return;
      setState(() {
        _connectionError =
            'Connected, but could not save settings: '
            '${_safeError(error, apiKey: apiKey)}';
      });
    }
  }

  void _listenForLiveStatus(
    RepetierClient client,
    List<RemotePrinter> printers,
  ) {
    for (final printer in printers) {
      final subscription = client
          .watch(printerId: printer.id)
          .listen(
            (status) {
              if (_disposed || !identical(client, _client)) return;
              setState(() {
                _recordStatus(status);
                _liveError = null;
              });
            },
            onError: (Object error) {
              if (_disposed || !identical(client, _client)) return;
              setState(() => _liveError = _safeError(error));
            },
          );
      _statusSubscriptions[printer.id] = subscription;
    }
  }

  Future<void> _stopLiveSubscriptions() async {
    final subscriptions = _statusSubscriptions.values.toList();
    _statusSubscriptions.clear();
    await Future.wait(
      subscriptions.map((subscription) => subscription.cancel()),
    );
  }

  Future<void> _refreshSelectedPrinter() async {
    final client = _client;
    final printerId = _selectedPrinterId;
    if (client == null || printerId == null || _refreshing) return;
    setState(() {
      _refreshing = true;
      _sectionErrors.clear();
      _files = [];
      _history = [];
      _historySummary = [];
      _queue = [];
      _messages = [];
      _externalCommands = [];
      _webCalls = [];
      _gpioPins = [];
      _scripts = [];
      _webcams = [];
      _diskSpace = null;
      _modelGroups = [];
    });

    await Future.wait([
      _loadSection('status', () => client.status(printerId: printerId), (v) {
        _recordStatus(v);
      }),
      _loadSection('files', () => client.files(printerId: printerId), (v) {
        _files = v;
      }),
      _loadSection(
        'history',
        () => client.history(printerId: printerId, limit: 50),
        (v) => _history = v,
      ),
      _loadSection(
        'history summary',
        () => client.historySummary(DateTime.now().year, printerId: printerId),
        (v) => _historySummary = v,
      ),
      _loadSection('queue', () => client.jobQueue(printerId: printerId), (v) {
        _queue = v;
      }),
      _loadSection(
        'messages',
        () => client.messages(printerId: printerId),
        (v) => _messages = v,
      ),
      _loadSection(
        'model groups',
        () => client.modelGroups(printerId: printerId),
        (v) => _modelGroups = v,
      ),
      _loadSection(
        'storage',
        () => client.freeSpace(printerId: printerId),
        (v) => _diskSpace = v,
      ),
      _loadSection(
        'external commands',
        () => client.externalCommands(printerId: printerId),
        (v) => _externalCommands = v,
      ),
      _loadSection('web calls', () => client.webCalls(printerId: printerId), (
        v,
      ) {
        _webCalls = v;
      }),
      _loadSection('GPIO pins', () => client.gpioPins(printerId: printerId), (
        v,
      ) {
        _gpioPins = v;
      }),
      _loadSection(
        'printer scripts',
        () async {
          const names = ['start', 'end', 'kill', 'pause', 'resume'];
          return [
            for (final name in names)
              await client.script(name, printerId: printerId),
          ];
        },
        (v) {
          _scripts = v;
        },
      ),
      _loadSection('webcams', () => client.webcams(printerId: printerId), (v) {
        _webcams = v;
      }),
    ]);

    if (_disposed) return;
    setState(() => _refreshing = false);
  }

  List<String> _modelGroups = [];

  void _recordStatus(PrinterStatus status) {
    _statuses[status.printerId] = status;
    _temperatureHistories
        .putIfAbsent(status.printerId, TemperatureHistory.new)
        .record(DateTime.now(), status.temperatures);
  }

  Future<void> _loadSection<T>(
    String name,
    Future<T> Function() load,
    void Function(T value) accept,
  ) async {
    try {
      accept(await load());
    } on Object catch (error) {
      _sectionErrors[name] = _safeError(error);
    }
    if (!_disposed) setState(() {});
  }

  Future<void> _forgetSavedKey() async {
    try {
      await _settings.forgetApiKey();
      if (_disposed) return;
      setState(() {
        _apiKeyController.clear();
        _rememberApiKey = false;
        _connectionError = null;
      });
    } on Object catch (error) {
      if (!_disposed) {
        setState(() {
          _connectionError =
              'Could not remove the saved API key: ${_safeError(error)}';
        });
      }
    }
  }

  String _safeError(Object error, {String? apiKey}) {
    var message = error.toString();
    final secret = apiKey ?? _apiKeyController.text;
    if (secret.isNotEmpty) message = message.replaceAll(secret, '[redacted]');
    return message.replaceAll(
      RegExp(r'([?&]apikey=)[^&\s]+', caseSensitive: false),
      r'$1[redacted]',
    );
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_stopLiveSubscriptions());
    unawaited(_client?.close());
    _urlController.dispose();
    _apiKeyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final connected = _client != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Repetier Live Tester'),
        actions: [
          if (connected)
            IconButton(
              tooltip: 'Refresh selected printer',
              onPressed: _refreshing ? null : _refreshSelectedPrinter,
              icon: const Icon(Icons.refresh),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          _connectionPanel(),
          if (connected) _printerSelector(),
          Expanded(child: connected ? _dataTabs() : _welcomePanel()),
        ],
      ),
    );
  }

  Widget _connectionPanel() => Card(
    margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _urlController,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: 'Repetier server URL',
                    hintText: 'http://printer.local:3344',
                    prefixIcon: Icon(Icons.link),
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _connect(),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _apiKeyController,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    labelText: 'API key',
                    prefixIcon: Icon(Icons.key),
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _connect(),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                onPressed: _connecting ? null : _connect,
                icon: _connecting
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cable),
                label: Text(_connecting ? 'Connecting' : 'Connect'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Checkbox(
                value: _rememberApiKey,
                onChanged: (value) =>
                    setState(() => _rememberApiKey = value ?? false),
              ),
              const Text('Remember API key in Windows secure storage'),
              const Spacer(),
              TextButton.icon(
                onPressed: _apiKeyController.text.isEmpty
                    ? null
                    : _forgetSavedKey,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Forget saved key'),
              ),
            ],
          ),
          if (_connectionError case final error?) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
          if (_client != null && _serverInfo != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '${_serverInfo!.name ?? 'Repetier-Server'} '
                '${_serverInfo!.version ?? ''} · ${_printers.length} printer(s)',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (_liveError case final error?)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Live status: $error',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _printerSelector() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Row(
      children: [
        const Icon(Icons.print_outlined),
        const SizedBox(width: 8),
        const Text('Printer'),
        const SizedBox(width: 12),
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _selectedPrinterId,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final printer in _printers)
                    DropdownMenuItem(
                      value: printer.id,
                      child: Text(
                        '${printer.name} (${printer.id})',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _refreshing
                    ? null
                    : (id) {
                        if (id == null) return;
                        setState(() => _selectedPrinterId = id);
                        unawaited(_refreshSelectedPrinter());
                      },
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        if (_refreshing)
          const SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
      ],
    ),
  );

  Widget _welcomePanel() => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 620),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.monitor_heart_outlined,
                size: 54,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                'Read-only connection tester',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 12),
              const Text(
                'Connect to inspect printer status and WebSocket updates, '
                'webcams, files and slicer metadata, history, queue, and '
                'read-only server features. Printer commands, uploads, '
                'deletions, G-code downloads, and history reports are not '
                'available in this app.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              const Text(
                'The URL is remembered in app preferences. The API key is '
                'stored only after a successful connection and protected by '
                'Windows secure storage.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _dataTabs() => DefaultTabController(
    length: 5,
    child: Column(
      children: [
        const TabBar(
          isScrollable: true,
          tabs: [
            Tab(icon: Icon(Icons.dashboard_outlined), text: 'Status'),
            Tab(icon: Icon(Icons.videocam_outlined), text: 'Webcams'),
            Tab(icon: Icon(Icons.folder_outlined), text: 'Files'),
            Tab(icon: Icon(Icons.history), text: 'History'),
            Tab(icon: Icon(Icons.storage_outlined), text: 'Server'),
          ],
        ),
        Expanded(
          child: TabBarView(
            children: [
              _statusTab(),
              _webcamsTab(),
              _filesTab(),
              _historyTab(),
              _serverTab(),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _statusTab() {
    final selectedId = _selectedPrinterId;
    final status = selectedId == null ? null : _statuses[selectedId];
    return _scrollContent([
      _sectionError('status'),
      _sectionError('storage'),
      _sectionCard('WebSocket live status', [
        if (status == null)
          const Text('Waiting for the first status update…')
        else ...[
          _keyValue('State', status.state.name),
          _keyValue('File', status.fileName ?? '—'),
          _keyValue('Progress', _percent(status.progress)),
          _keyValue('Print time', _duration(status.printDuration)),
          _keyValue('Remaining', _duration(status.remaining)),
          if (status.message case final message?) _keyValue('Message', message),
          if (status.temperatures.isEmpty)
            const Text('No temperature readings reported.')
          else
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                for (final temp in status.temperatures)
                  Chip(
                    label: Text(
                      '${temp.sensor}: ${temp.actual.toStringAsFixed(1)}°C'
                      '${temp.target == null ? '' : ' / ${temp.target!.toStringAsFixed(1)}°C'}',
                    ),
                  ),
              ],
            ),
        ],
      ]),
      _temperatureChart(selectedId),
      if (_diskSpace case final space?) _storageCard(space),
      _sectionCard('Printers', [
        for (final printer in _printers) _printerTile(printer, selectedId),
      ]),
    ]);
  }

  Widget _printerTile(RemotePrinter printer, String? selectedId) {
    final status = _statuses[printer.id];
    final state = status?.state ?? printer.state;
    final progress = status?.progress;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(_stateIcon(state)),
      title: Text(printer.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${printer.id} · ${state.name}'),
          if (status?.fileName case final fileName?)
            Text('Current file: $fileName'),
          if (progress case final value?)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Expanded(child: LinearProgressIndicator(value: value)),
                  const SizedBox(width: 10),
                  Text(_percent(value)),
                ],
              ),
            ),
          if (status?.remaining case final remaining?)
            Text('Remaining: ${_duration(remaining)}'),
        ],
      ),
      trailing: printer.id == selectedId
          ? const Icon(Icons.radio_button_checked)
          : null,
      onTap: () => _selectPrinter(printer.id),
    );
  }

  Widget _webcamsTab() => _scrollContent([
    _sectionError('webcams'),
    if (_webcams.isEmpty)
      const _EmptyPanel('No webcams configured for this printer.')
    else
      for (final webcam in _webcams)
        _sectionCard(webcam.name, [
          _keyValue('Service', webcam.service.name),
          if (webcam.streamUri case final uri?)
            _keyValue('Stream', _safeUriLabel(uri)),
          if (webcam.snapshotUri case final uri?) ...[
            _keyValue('Snapshot', _safeUriLabel(uri)),
            const SizedBox(height: 8),
            if (uri.queryParameters.containsKey('apikey'))
              Align(
                alignment: Alignment.centerRight,
                child: OutlinedButton.icon(
                  onPressed: () => _openWebcam(uri),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open snapshot externally…'),
                ),
              ),
          ],
          if (webcam.streamUri != null || webcam.snapshotUri != null)
            WebcamPreview(
              key: ValueKey(webcam.streamUri ?? webcam.snapshotUri),
              streamUri: webcam.streamUri,
              snapshotUri: webcam.snapshotUri,
            ),
          if (webcam.streamUri case final uri?)
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                onPressed: () => _openWebcam(uri),
                icon: const Icon(Icons.open_in_new),
                label: const Text('Open stream externally…'),
              ),
            ),
        ]),
  ]);

  Widget _storageCard(RepetierDiskSpace space) {
    final theme = Theme.of(context);
    final capacity = space.capacity;
    if (capacity <= 0) {
      return _sectionCard('Server storage', [
        const Text('The server did not report a valid storage capacity.'),
      ]);
    }

    final free = space.free.clamp(0, capacity).toInt();
    final available = space.available.clamp(0, free).toInt();
    final used = capacity - free;
    final reserved = free - available;
    final usedColor = theme.colorScheme.primary;
    final availableColor = theme.colorScheme.tertiary;
    final reservedColor = theme.colorScheme.secondary;
    final sections = [
      if (used > 0)
        PieChartSectionData(
          value: used.toDouble(),
          color: usedColor,
          radius: 34,
          title: '',
        ),
      if (available > 0)
        PieChartSectionData(
          value: available.toDouble(),
          color: availableColor,
          radius: 34,
          title: '',
        ),
      if (reserved > 0)
        PieChartSectionData(
          value: reserved.toDouble(),
          color: reservedColor,
          radius: 34,
          title: '',
        ),
    ];

    return _sectionCard('Server storage', [
      Row(
        children: [
          SizedBox(
            width: 180,
            height: 180,
            child: PieChart(
              PieChartData(
                sections: sections,
                centerSpaceRadius: 48,
                sectionsSpace: 2,
              ),
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _storageLegend('Used', used, usedColor),
                _storageLegend('Available', available, availableColor),
                _storageLegend('Reserved', reserved, reservedColor),
                const Divider(),
                _keyValue('Capacity', _bytes(capacity)),
              ],
            ),
          ),
        ],
      ),
    ]);
  }

  Widget _storageLegend(String label, int bytes, Color color) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(label)),
        Text(_bytes(bytes)),
      ],
    ),
  );

  Widget _temperatureChart(String? printerId) {
    final now = DateTime.now();
    final series = printerId == null
        ? const <String, List<TemperatureSample>>{}
        : _temperatureHistories[printerId]?.snapshot(now) ??
              const <String, List<TemperatureSample>>{};
    if (series.isEmpty) {
      return _sectionCard('Temperature history · last 5 minutes', [
        const Text('Waiting for live temperature readings…'),
        const SizedBox(height: 4),
        Text(
          'Readings are cached in memory from live updates and are not '
          'restored after the app closes.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ]);
    }

    final entries = series.entries.toList();
    final allSamples = series.values.expand((samples) => samples);
    final temperatures = allSamples.map((sample) => sample.actual).toList();
    final minTemperature = temperatures.reduce((a, b) => a < b ? a : b);
    final maxTemperature = temperatures.reduce((a, b) => a > b ? a : b);
    final minY = (minTemperature - 5).clamp(0, double.infinity).floorToDouble();
    final maxY = (maxTemperature + 5).ceilToDouble().clamp(
      minY + 10,
      double.infinity,
    );
    final cutoff = now.subtract(TemperatureHistory.window);
    final colors = [
      Theme.of(context).colorScheme.primary,
      Theme.of(context).colorScheme.tertiary,
      Theme.of(context).colorScheme.secondary,
      Theme.of(context).colorScheme.error,
      Theme.of(context).colorScheme.onSurface,
    ];

    return _sectionCard('Temperature history · last 5 minutes', [
      SizedBox(
        height: 250,
        child: LineChart(
          LineChartData(
            minX: 0,
            maxX: 5,
            minY: minY,
            maxY: maxY.toDouble(),
            gridData: const FlGridData(show: true),
            borderData: FlBorderData(show: true),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(
                sideTitles: SideTitles(showTitles: false),
              ),
              rightTitles: const AxisTitles(
                sideTitles: SideTitles(showTitles: false),
              ),
              leftTitles: AxisTitles(
                axisNameWidget: const Text('°C'),
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 44,
                  getTitlesWidget: (value, meta) => Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(value.toStringAsFixed(0)),
                  ),
                ),
              ),
              bottomTitles: AxisTitles(
                axisNameWidget: const Text('Time ago'),
                sideTitles: SideTitles(
                  showTitles: true,
                  interval: 2.5,
                  reservedSize: 30,
                  getTitlesWidget: (value, meta) => Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      value < 0.1
                          ? '-5m'
                          : value > 4.9
                          ? 'now'
                          : '-${(5 - value).toStringAsFixed(1)}m',
                    ),
                  ),
                ),
              ),
            ),
            lineBarsData: [
              for (var index = 0; index < entries.length; index++)
                LineChartBarData(
                  spots: [
                    for (final sample in entries[index].value)
                      FlSpot(
                        sample.timestamp.difference(cutoff).inMilliseconds /
                            Duration.millisecondsPerMinute,
                        sample.actual,
                      ),
                  ],
                  isCurved: true,
                  color: colors[index % colors.length],
                  barWidth: 2,
                  dotData: FlDotData(show: entries[index].value.length == 1),
                ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 16,
        runSpacing: 8,
        children: [
          for (var index = 0; index < entries.length; index++)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 12,
                  height: 3,
                  color: colors[index % colors.length],
                ),
                const SizedBox(width: 6),
                Text(entries[index].key),
              ],
            ),
        ],
      ),
      const SizedBox(height: 8),
      Text(
        'Live samples are cached in memory; no server-side temperature '
        'history is requested.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ]);
  }

  Widget _filesTab() => _scrollContent([
    _sectionError('files'),
    _sectionError('storage'),
    if (_diskSpace case final space?)
      _sectionCard('Storage details', [
        _keyValue('Capacity', _bytes(space.capacity)),
        _keyValue('Free', _bytes(space.free)),
        _keyValue('Available', _bytes(space.available)),
        _keyValue('Used', _bytes(space.used)),
      ]),
    if (_files.isEmpty)
      const _EmptyPanel('No files found for this printer.')
    else
      _sectionCard('Files (${_files.length})', [
        for (final file in _files) _FileTile(client: _client!, file: file),
      ]),
  ]);

  Widget _historyTab() => _scrollContent([
    _sectionError('history'),
    _sectionError('history summary'),
    if (_historySummary.isNotEmpty)
      _sectionCard('Monthly summary (${DateTime.now().year})', [
        for (final summary in _historySummary)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              '${summary.year}-${summary.month.toString().padLeft(2, '0')}',
            ),
            subtitle: Text(
              '${summary.jobs} jobs · ${summary.finished} finished · '
              '${summary.aborted} aborted · '
              '${summary.filamentMm.toStringAsFixed(0)} mm filament',
            ),
            trailing: Text(summary.costs.toStringAsFixed(2)),
          ),
      ]),
    if (_history.isEmpty)
      const _EmptyPanel('No print history returned.')
    else
      _sectionCard('Recent jobs (${_history.length})', [
        for (final entry in _history)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(_jobIcon(entry.job.status)),
            title: Text(entry.job.fileName),
            subtitle: Text(
              '${entry.job.status.name} · '
              '${entry.job.startedAt?.toLocal() ?? 'start time unknown'}'
              '${entry.printerName == null ? '' : ' · ${entry.printerName}'}',
            ),
            trailing: Text(
              entry.job.printDuration == null
                  ? '—'
                  : _duration(entry.job.printDuration),
            ),
          ),
      ]),
  ]);

  Widget _serverTab() => _scrollContent([
    _sectionError('queue'),
    _sectionError('messages'),
    _sectionError('model groups'),
    _sectionError('storage'),
    _sectionError('external commands'),
    _sectionError('web calls'),
    _sectionError('GPIO pins'),
    _sectionError('printer scripts'),
    _sectionError('webcams'),
    _sectionCard(
      'Queue (${_queue.length})',
      _queue.isEmpty
          ? [const Text('No jobs in the queue.')]
          : [
              for (final job in _queue)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(job.name),
                  subtitle: Text(
                    'ID ${job.id} · ${job.state ?? 'state unknown'}'
                    '${job.progress == null ? '' : ' · ${_percent(job.progress)}'}',
                  ),
                ),
            ],
    ),
    _sectionCard(
      'Messages (${_messages.length})',
      _messages.isEmpty
          ? [const Text('No messages.')]
          : [
              for (final message in _messages)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(message.text),
                  subtitle: Text(message.date ?? ''),
                ),
            ],
    ),
    _sectionCard('Model groups', [
      _modelGroups.isEmpty
          ? const Text('No groups returned.')
          : Text(_modelGroups.join(' · ')),
    ]),
    _sectionCard(
      'External commands (not executed)',
      _externalCommands.isEmpty
          ? [const Text('None configured.')]
          : [
              for (final command in _externalCommands)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(command.name),
                  subtitle: Text(command.confirm ?? 'No confirmation text'),
                ),
            ],
    ),
    _sectionCard(
      'Web calls (not executed)',
      _webCalls.isEmpty
          ? [const Text('None configured.')]
          : [
              for (final call in _webCalls)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(call.displayName ?? call.name),
                  subtitle: Text(
                    '${call.name} · ${call.question ?? 'No confirmation text'}',
                  ),
                ),
            ],
    ),
    _sectionCard(
      'GPIO pins (read only)',
      _gpioPins.isEmpty
          ? [const Text('No GPIO pins returned.')]
          : [
              for (final pin in _gpioPins)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(pin.displayName ?? pin.name),
                  subtitle: Text(pin.description ?? pin.name),
                  trailing: Text(
                    pin.state == null
                        ? 'unknown'
                        : pin.state!
                        ? 'on'
                        : 'off',
                  ),
                ),
            ],
    ),
    _sectionCard(
      'Printer scripts (read only)',
      _scripts.isEmpty
          ? [const Text('No scripts returned.')]
          : [
              for (final script in _scripts)
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(script.name),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: SelectableText(
                        script.content.isEmpty
                            ? '(empty script)'
                            : script.content,
                      ),
                    ),
                  ],
                ),
            ],
    ),
  ]);

  Widget _scrollContent(List<Widget> children) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
    children: [
      for (final child in children)
        Padding(padding: const EdgeInsets.only(bottom: 12), child: child),
    ],
  );

  Widget _sectionCard(String title, List<Widget> children) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const Divider(),
          ...children,
        ],
      ),
    ),
  );

  Widget _sectionError(String name) {
    final error = _sectionErrors[name];
    if (error == null) return const SizedBox.shrink();
    return Card(
      color: Theme.of(context).colorScheme.errorContainer,
      child: ListTile(
        leading: const Icon(Icons.warning_amber_outlined),
        title: Text('$name request failed'),
        subtitle: Text(error),
      ),
    );
  }

  Widget _keyValue(String key, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 130, child: Text(key)),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );

  Future<void> _selectPrinter(String printerId) async {
    if (_selectedPrinterId == printerId || _refreshing) return;
    setState(() => _selectedPrinterId = printerId);
    await _refreshSelectedPrinter();
  }

  Future<void> _openWebcam(Uri uri) async {
    final display = _safeUriLabel(uri);
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Open webcam URL?'),
        content: Text(
          'This opens $display in your default browser. The webcam URL may '
          'contain access credentials and can be recorded by browser history '
          'or network logs.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Open'),
          ),
        ],
      ),
    );
    if (approved != true) return;
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication) &&
          mounted) {
        setState(() => _liveError = 'Could not open the webcam URL.');
      }
    } on Object {
      if (mounted) {
        setState(() => _liveError = 'Could not open the webcam URL.');
      }
    }
  }

  String _safeUriLabel(Uri uri) {
    final path = uri.path.isEmpty ? '/' : uri.path;
    final query = [
      if (uri.queryParameters['cam'] case final cam?) 'cam=$cam',
      if (uri.queryParameters.containsKey('apikey')) 'apikey=[redacted]',
      if (uri.queryParameters.keys.any(
        (key) => key != 'cam' && key != 'apikey',
      ))
        '[other query hidden]',
    ];
    return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}$path'
        '${query.isEmpty ? '' : '?${query.join('&')}'}';
  }
}

class _EmptyPanel extends StatelessWidget {
  const _EmptyPanel(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Center(child: Text(message)),
    ),
  );
}

class WebcamPreview extends StatefulWidget {
  const WebcamPreview({
    required this.streamUri,
    required this.snapshotUri,
    super.key,
  });

  final Uri? streamUri;
  final Uri? snapshotUri;

  @override
  State<WebcamPreview> createState() => _WebcamPreviewState();
}

class _WebcamPreviewState extends State<WebcamPreview> {
  static const _refreshInterval = Duration(seconds: 2);
  static const _reconnectDelay = Duration(seconds: 2);
  static const _requestTimeout = Duration(seconds: 10);
  static const _maxImageBytes = 10 * 1024 * 1024;

  late final HttpClient _httpClient;
  Timer? _timer;
  Uint8List? _imageBytes;
  DateTime? _lastUpdated;
  String? _error;
  var _loading = false;

  @override
  void initState() {
    super.initState();
    _httpClient = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    if (widget.streamUri case final uri?) {
      unawaited(_watchStream(uri));
    } else {
      _refreshSnapshot();
      _timer = Timer.periodic(_refreshInterval, (_) => _refreshSnapshot());
    }
  }

  Future<void> _refreshSnapshot() async {
    if (_loading) return;
    _loading = true;
    try {
      final uri = widget.snapshotUri;
      if (uri == null) return;
      final request = await _httpClient.getUrl(uri);
      request.followRedirects = false;
      request.headers
        ..set(HttpHeaders.acceptHeader, 'image/jpeg,image/*')
        ..set(HttpHeaders.cacheControlHeader, 'no-cache')
        ..set(HttpHeaders.pragmaHeader, 'no-cache');
      final response = await request.close().timeout(_requestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        if (mounted) {
          setState(() {
            _error = 'Snapshot request failed (HTTP ${response.statusCode}).';
          });
        }
        return;
      }

      final image = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(_requestTimeout)) {
        if (image.length + chunk.length > _maxImageBytes) {
          if (mounted) {
            setState(() => _error = 'Snapshot exceeded the 10 MB limit.');
          }
          return;
        }
        image.add(chunk);
      }
      final bytes = image.takeBytes();
      if (bytes.isEmpty) throw const FormatException('Empty webcam snapshot');
      if (!mounted) return;
      setState(() {
        _imageBytes = bytes;
        _lastUpdated = DateTime.now();
        _error = null;
      });
    } on Object {
      if (mounted) {
        setState(() {
          _error = 'Snapshot could not be loaded. Check server access.';
        });
      }
    } finally {
      _loading = false;
    }
  }

  Future<void> _watchStream(Uri uri) async {
    while (mounted) {
      try {
        await _receiveStream(uri);
        if (mounted) {
          setState(() => _error = 'Stream ended. Reconnecting…');
        }
      } on Object {
        if (mounted) {
          setState(() => _error = 'Live stream unavailable. Retrying…');
        }
      }
      if (mounted) await Future<void>.delayed(_reconnectDelay);
    }
  }

  Future<void> _receiveStream(Uri uri) async {
    final request = await _httpClient.getUrl(uri);
    request.followRedirects = false;
    request.headers
      ..set(HttpHeaders.acceptHeader, 'multipart/x-mixed-replace')
      ..set(HttpHeaders.cacheControlHeader, 'no-cache')
      ..set(HttpHeaders.pragmaHeader, 'no-cache');
    final response = await request.close().timeout(_requestTimeout);
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    final contentType = response.headers.contentType;
    if (contentType?.mimeType != 'multipart/x-mixed-replace') {
      throw const FormatException('Unexpected webcam stream content type');
    }
    var boundary = contentType!.parameters['boundary'];
    if (boundary == null || boundary.isEmpty) {
      throw const FormatException('Webcam stream has no multipart boundary');
    }
    await for (final frame in mjpegFrames(
      response.timeout(_requestTimeout),
      boundary: boundary,
      maxFrameBytes: _maxImageBytes,
    )) {
      if (!mounted) return;
      setState(() {
        _imageBytes = frame;
        _lastUpdated = DateTime.now();
        _error = null;
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _httpClient.close(force: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final imageBytes = _imageBytes;
    return Column(
      children: [
        SizedBox(
          height: 260,
          child: Center(
            child: imageBytes == null
                ? Text(_error ?? 'Loading webcam snapshot…')
                : Image.memory(
                    imageBytes,
                    fit: BoxFit.contain,
                    errorBuilder: (context, error, stackTrace) => const Text(
                      'The server response is not a supported image.',
                    ),
                  ),
          ),
        ),
        if (_error case final error?)
          Align(alignment: Alignment.centerLeft, child: Text(error)),
        if (_lastUpdated case final updated?)
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '${widget.streamUri == null ? 'Snapshot refreshes every 2 seconds' : 'Live stream'}'
              ' · updated ${updated.toLocal()}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

class _FileTile extends StatefulWidget {
  const _FileTile({required this.client, required this.file});

  final RepetierClient client;
  final RemoteFile file;

  @override
  State<_FileTile> createState() => _FileTileState();
}

class _FileTileState extends State<_FileTile> {
  Future<SlicedFileMetadata?>? _metadataFuture;
  Future<Uint8List>? _thumbnailFuture;

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      leading: const Icon(Icons.insert_drive_file_outlined),
      title: Text(widget.file.name),
      subtitle: Text(
        '${widget.file.group ?? 'default group'} · ${_bytes(widget.file.size)}'
        '${widget.file.modified == null ? '' : ' · ${widget.file.modified!.toLocal()}'}',
      ),
      onExpansionChanged: (expanded) {
        if (!expanded || _metadataFuture != null) return;
        setState(() {
          _metadataFuture = widget.client.fileMetadata(widget.file);
        });
      },
      children: [_metadataContent()],
    );
  }

  Widget _metadataContent() {
    final request = _metadataFuture;
    if (request == null) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Text('Expand to fetch slicer metadata and thumbnail.'),
      );
    }
    return FutureBuilder<SlicedFileMetadata?>(
      future: request,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const ListTile(
            leading: Icon(Icons.warning_amber_outlined),
            title: Text('Metadata request failed.'),
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: LinearProgressIndicator(),
          );
        }
        final metadata = snapshot.data;
        if (metadata == null) {
          return const ListTile(title: Text('No slicer metadata returned.'));
        }
        final thumbnail = metadata.thumbnails.lastOrNull;
        if (thumbnail != null) {
          _thumbnailFuture ??= widget.client.thumbnailBytes(thumbnail);
        }
        return Column(
          children: [
            if (_thumbnailFuture case final thumbnailRequest?)
              FutureBuilder<Uint8List>(
                future: thumbnailRequest,
                builder: (context, image) {
                  if (image.hasError) {
                    return const ListTile(
                      leading: Icon(Icons.image_not_supported_outlined),
                      title: Text('Thumbnail unavailable.'),
                    );
                  }
                  if (image.connectionState != ConnectionState.done) {
                    return const Padding(
                      padding: EdgeInsets.all(16),
                      child: LinearProgressIndicator(),
                    );
                  }
                  return Padding(
                    padding: const EdgeInsets.all(8),
                    child: Image.memory(
                      image.data!,
                      height: 180,
                      fit: BoxFit.contain,
                    ),
                  );
                },
              ),
            if (metadata.estimatedPrintTime case final duration?)
              ListTile(
                dense: true,
                title: const Text('Estimated print time'),
                trailing: Text(_duration(duration)),
              ),
            if (metadata.filament.isNotEmpty)
              ListTile(
                dense: true,
                title: const Text('Filament per extruder'),
                subtitle: Text(
                  metadata.filament
                      .map(
                        (filament) =>
                            'T${filament.tool}: '
                            '${filament.lengthMm?.toStringAsFixed(1) ?? '—'} mm',
                      )
                      .join(' · '),
                ),
              ),
          ],
        );
      },
    );
  }
}

IconData _stateIcon(PrinterState state) => switch (state) {
  PrinterState.printing => Icons.print,
  PrinterState.paused => Icons.pause_circle_outline,
  PrinterState.idle => Icons.check_circle_outline,
  PrinterState.error => Icons.error_outline,
  PrinterState.offline => Icons.cloud_off_outlined,
  PrinterState.unknown => Icons.help_outline,
};

IconData _jobIcon(PrintJobStatus status) => switch (status) {
  PrintJobStatus.completed => Icons.check_circle_outline,
  PrintJobStatus.cancelled => Icons.cancel_outlined,
  PrintJobStatus.failed => Icons.error_outline,
  PrintJobStatus.inProgress => Icons.print,
  PrintJobStatus.unknown => Icons.help_outline,
};

String _percent(double? value) =>
    value == null ? '—' : '${(value * 100).toStringAsFixed(1)}%';

String _duration(Duration? value) {
  if (value == null) return '—';
  final hours = value.inHours;
  final minutes = value.inMinutes.remainder(60);
  final seconds = value.inSeconds.remainder(60);
  return hours > 0
      ? '${hours}h ${minutes}m'
      : minutes > 0
      ? '${minutes}m ${seconds}s'
      : '${seconds}s';
}

String _bytes(int? value) {
  if (value == null) return '—';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var size = value.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  return '${size.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
}
