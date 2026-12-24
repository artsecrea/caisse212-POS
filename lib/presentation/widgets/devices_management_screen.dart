// filepath: /home/arecrea/prj/posecrea/lib/presentation/widgets/devices_management_screen.dart

import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart' as widgets;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:data_table_2/data_table_2.dart';
import 'package:loggecrea/loggecrea.dart';
import 'package:drift/drift.dart' as drift;
import '../../providers/device_providers.dart';
import '../../providers/socket_order_providers.dart';
import '../../data/database/app_database.dart';
import '../../services/socket_service.dart';
import '../../providers/database_providers.dart';
import '../../services/kds_live_service.dart';
import '../../services/kiosk/kiosk_registry.dart';
import 'kiosk_panel.dart';
import '../../services/permission_service.dart';
import '../../utils/pos_log.dart';
import '../../utils/snackbar_helper.dart';

class DevicesManagementScreen extends ConsumerStatefulWidget {
  const DevicesManagementScreen({super.key});

  @override
  ConsumerState<DevicesManagementScreen> createState() => _DevicesManagementScreenState();
}

class _DevicesManagementScreenState extends ConsumerState<DevicesManagementScreen> {
  bool _isScanning = false;

  @override
  Widget build(BuildContext context) {
    final kdsListAsync = ref.watch(kdsListProvider);
    final kioskListAsync = ref.watch(kioskListProvider);

    

    return Scaffold(
      appBar: _buildAppBar(),
      body: Column(
        children: [
          _buildActionsBar(),
          const _LiveKdsPanel(),
          const KioskPanel(),
          Expanded(
            child: kdsListAsync.when(
              data: (kdsList) => kioskListAsync.when(
                data: (kioskList) {
                  return FutureBuilder<List<DeviceRowData>>(
                    future: _combineDevices(kdsList, kioskList),
                    builder: (context, snapshot) {
                      if (snapshot.connectionState == widgets.ConnectionState.waiting) {
                        return const Center(child: CircularProgressIndicator());
                      }
                      if (snapshot.hasError) {
                        return _buildErrorView(snapshot.error.toString());
                      }
                      final allDevices = snapshot.data ?? [];
                      if (allDevices.isEmpty) {
                        return _buildEmptyView();
                      }
                      return _buildDevicesTable(allDevices);
                    },
                  );
                },
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (err, stack) => _buildErrorView(err.toString()),
              ),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, stack) => _buildErrorView(err.toString()),
            ),
          ),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      title: const Text('Devices Management'),
      actions: [
        IconButton(
          icon: const Icon(Icons.refresh),
          onPressed: () => setState(() {}),
          tooltip: 'Refresh',
        ),
        const SizedBox(width: 8),
      ],
    );
  }

  Widget _buildActionsBar() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          ElevatedButton.icon(
            onPressed: _isScanning ? null : _scanNetwork,
            icon: _isScanning
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.radar),
            label: Text(_isScanning ? 'Scanning...' : 'Scan Network'),
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            ),
          ),
          const SizedBox(width: 16),
          OutlinedButton.icon(
            onPressed: _showAddDeviceDialog,
            icon: const Icon(Icons.add),
            label: const Text('Add Device'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDevicesTable(List<DeviceRowData> devices) {
    return DataTable2(
      columnSpacing: 12,
      horizontalMargin: 12,
      minWidth: 1000,
      headingRowColor: MaterialStateProperty.all(Theme.of(context).colorScheme.surfaceContainerHighest),
      columns: const [
        DataColumn2(label: Text('ID', style: TextStyle(fontWeight: FontWeight.bold)), size: ColumnSize.S),
        DataColumn2(label: Text('Name', style: TextStyle(fontWeight: FontWeight.bold)), size: ColumnSize.M),
        DataColumn2(label: Text('Type', style: TextStyle(fontWeight: FontWeight.bold)), size: ColumnSize.S),
        DataColumn2(label: Text('Station', style: TextStyle(fontWeight: FontWeight.bold)), size: ColumnSize.M),
        DataColumn2(label: Text('IP Address', style: TextStyle(fontWeight: FontWeight.bold)), size: ColumnSize.M),
        DataColumn2(label: Text('Port', style: TextStyle(fontWeight: FontWeight.bold)), size: ColumnSize.S),
        DataColumn2(label: Text('Location', style: TextStyle(fontWeight: FontWeight.bold)), size: ColumnSize.M),
        DataColumn2(label: Text('Status', style: TextStyle(fontWeight: FontWeight.bold)), size: ColumnSize.S),
        DataColumn2(label: Text('Actions', style: TextStyle(fontWeight: FontWeight.bold)), size: ColumnSize.L, fixedWidth: 180),
      ],
      rows: devices.map((device) => _buildDataRow(device)).toList(),
    );
  }

  DataRow _buildDataRow(DeviceRowData device) {
    return DataRow(
      cells: [
        DataCell(Text(device.id.toString())),
        DataCell(Text(device.name)),
        DataCell(_buildTypeChip(device.type)),
        DataCell(Text(device.stationName ?? (device.type == 'KDS' ? 'Not assigned' : 'N/A'))),
        DataCell(Text(device.ip ?? 'N/A')),
        DataCell(Text(device.port?.toString() ?? 'N/A')),
        DataCell(Text(device.location ?? 'N/A')),
        DataCell(_liveStatusChip(device)),
        DataCell(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.visibility, size: 20),
                onPressed: () => _showDeviceDetails(device),
                tooltip: 'View Details',
              ),
              IconButton(
                icon: const Icon(Icons.edit, size: 20),
                onPressed: () => _showEditDeviceDialog(device),
                tooltip: 'Edit Device',
              ),
              IconButton(
                icon: const Icon(Icons.delete, size: 20, color: Colors.red),
                onPressed: () => _deleteDevice(device),
                tooltip: 'Delete Device',
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTypeChip(String type) {
    final color = type == 'KDS' ? Colors.purple : Colors.blue;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color),
      ),
      child: Text(
        type,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w600,
          fontSize: 12,
        ),
      ),
    );
  }

  /// A KDS row is connected when a screen of that name is talking to this
  /// till right now (the name typed on the screen, matched case-insensitively).
  /// Its own consumer, so presence ticks do not rebuild the table.
  Widget _liveStatusChip(DeviceRowData device) {
    if (device.type != 'KDS') return _buildStatusChip(device.isConnected);
    return Consumer(builder: (context, ref, _) {
      ref.watch(kdsPresenceSnapshotProvider);
      return _buildStatusChip(
          ref.read(kdsPresenceProvider).isOnline(device.name));
    });
  }

  Widget _buildStatusChip(bool isConnected) {
    final color = isConnected ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant;
    final text = isConnected ? 'Connected' : 'Disconnected';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w600,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyView() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.devices, size: 64, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 16),
          Text(
            'No devices found',
            style: TextStyle(fontSize: 18, color: Theme.of(context).colorScheme.onSurfaceVariant, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            'Click "Scan Network" to discover devices or "Add Device" to add manually',
            style: TextStyle(fontSize: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorView(String error) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.error_outline, size: 64, color: Colors.red[400]),
          const SizedBox(height: 16),
          Text(
            'Error loading devices',
            style: TextStyle(fontSize: 18, color: Theme.of(context).colorScheme.onSurfaceVariant, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            error,
            style: TextStyle(fontSize: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  // Helper Functions

  Future<List<DeviceRowData>> _combineDevices(
    List<KDS> kdsList,
    List<Kiosk> kioskList,
  ) async {
    final devices = <DeviceRowData>[];
    final database = ref.read(databaseProvider);

    for (final kds in kdsList) {
      String? stationName;
      if (kds.stationId != null) {
        final station = await (database.select(database.stations)
              ..where((tbl) => tbl.id.equals(kds.stationId!)))
            .getSingleOrNull();
        stationName = station?.name;
      }

      devices.add(DeviceRowData(
        id: kds.id,
        name: kds.name,
        type: 'KDS',
        ip: kds.ip,
        port: kds.port,
        location: kds.location,
        isActive: kds.isActive,
        isConnected: false,
        description: kds.description,
        stationId: kds.stationId,
        stationName: stationName,
      ));
    }

    for (final kiosk in kioskList) {
      devices.add(DeviceRowData(
        id: kiosk.id,
        name: kiosk.name,
        type: 'KIOSK',
        ip: kiosk.ip,
        port: kiosk.port,
        location: kiosk.location,
        isActive: kiosk.isActive,
        isConnected: ref.read(kioskRegistryProvider).isOnline(kiosk.id),
        description: kiosk.description,
      ));
    }

    return devices;
  }

  // CRUD Operations

  void _scanNetwork() async {
    setState(() => _isScanning = true);

    try {

      if (mounted) {
        //
        // if (discoveredDevices.isEmpty) {
        //   SnackBarHelper.showToast('No devices found on network');
        // } else {
        //   _showDiscoveredDevicesDialog(discoveredDevices);
        // }
      }
    } catch (e) {
      if (mounted) {
        SnackBarHelper.showToast('Error scanning network: $e', kind: ToastKind.error);
      }
    } finally {
      if (mounted) {
        setState(() => _isScanning = false);
      }
    }
  }

  /// Returns true if the user has [permission]; otherwise shows a snackbar.
  bool _requirePermission(String permission) {
    if (ref.read(permissionServiceProvider).hasPermission(permission)) return true;
    SnackBarHelper.showToast('You do not have permission to perform this action', kind: ToastKind.error);
    return false;
  }

  void _showAddDeviceDialog() {
    if (!_requirePermission(Permissions.devicesUpdate)) return;
    showDialog(
      context: context,
      builder: (context) => const _DeviceFormDialog(),
    );
  }

  void _showEditDeviceDialog(DeviceRowData device) {
    if (!_requirePermission(Permissions.devicesUpdate)) return;
    showDialog(
      context: context,
      builder: (context) => _DeviceFormDialog(device: device),
    );
  }

  void _showDeviceDetails(DeviceRowData device) {
    showDialog(
      context: context,
      builder: (context) => _DeviceDetailsDialog(device: device),
    );
  }

  void _deleteDevice(DeviceRowData device) async {
    if (!_requirePermission(Permissions.devicesDelete)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Device'),
        content: Text('Are you sure you want to delete device "${device.name}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        final deviceRepo = ref.read(deviceRepositoryProvider);
        await deviceRepo.deleteDevice(device.id, device.type);

        if (mounted) {
          SnackBarHelper.showToast('Device deleted successfully', kind: ToastKind.info);
        }
      } catch (e) {
        if (mounted) {
          SnackBarHelper.showToast('Error deleting device: $e', kind: ToastKind.error);
        }
      }
    }
  }
}

// Device Row Data Model
class DeviceRowData {
  final int id;
  final String name;
  final String type;
  final String? ip;
  final int? port;
  final String? location;
  final bool isActive;
  final bool isConnected;
  final String? description;
  final int? stationId;
  final String? stationName;

  DeviceRowData({
    required this.id,
    required this.name,
    required this.type,
    this.ip,
    this.port,
    this.location,
    required this.isActive,
    required this.isConnected,
    this.description,
    this.stationId,
    this.stationName,
  });
}

// Device Form Dialog
class _DeviceFormDialog extends ConsumerStatefulWidget {
  final DeviceRowData? device;

  const _DeviceFormDialog({this.device});

  @override
  ConsumerState<_DeviceFormDialog> createState() => _DeviceFormDialogState();
}

class _DeviceFormDialogState extends ConsumerState<_DeviceFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _nameController;
  late TextEditingController _ipController;
  late TextEditingController _portController;
  late TextEditingController _locationController;
  late TextEditingController _descriptionController;
  late String _type;
  late bool _isActive;
  int? _selectedStationId;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.device?.name ?? '');
    _ipController = TextEditingController(text: widget.device?.ip ?? '');
    _portController = TextEditingController(text: widget.device?.port?.toString() ?? '');
    _locationController = TextEditingController(text: widget.device?.location ?? '');
    _descriptionController = TextEditingController(text: widget.device?.description ?? '');
    _type = widget.device?.type ?? 'KDS';
    _isActive = widget.device?.isActive ?? true;
    _selectedStationId = widget.device?.stationId;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _ipController.dispose();
    _portController.dispose();
    _locationController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: Container(
        width: 500,
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.device == null ? 'Add Device' : 'Edit Device',
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 24),
              DropdownButtonFormField<String>(
                value: _type,
                decoration: const InputDecoration(
                  labelText: 'Device Type',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 'KDS', child: Text('KDS (Kitchen Display System)')),
                  DropdownMenuItem(value: 'KIOSK', child: Text('KIOSK')),
                ],
                onChanged: widget.device == null ? (value) => setState(() => _type = value!) : null,
              ),
              const SizedBox(height: 16),
              if (_type == 'KDS')
                _buildStationDropdown(),
              if (_type == 'KDS')
                const SizedBox(height: 16),
              TextFormField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  border: OutlineInputBorder(),
                ),
                validator: (value) => value?.isEmpty ?? true ? 'Name is required' : null,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _ipController,
                decoration: const InputDecoration(
                  labelText: 'IP Address',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _portController,
                decoration: const InputDecoration(
                  labelText: 'Port',
                  border: OutlineInputBorder(),
                ),
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _locationController,
                decoration: const InputDecoration(
                  labelText: 'Location',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _descriptionController,
                decoration: const InputDecoration(
                  labelText: 'Description',
                  border: OutlineInputBorder(),
                ),
                maxLines: 3,
              ),
              const SizedBox(height: 16),
              SwitchListTile(
                title: const Text('Active'),
                value: _isActive,
                onChanged: (value) => setState(() => _isActive = value),
              ),
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 16),
                  ElevatedButton(
                    onPressed: _saveDevice,
                    child: Text(widget.device == null ? 'Add' : 'Save'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStationDropdown() {
    final stationsAsync = ref.watch(stationListProvider);

    return stationsAsync.when(
      data: (stations) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: DropdownButtonFormField<int?>(
                value: _selectedStationId,
                decoration: const InputDecoration(
                  labelText: 'Station',
                  border: OutlineInputBorder(),
                  helperText: 'Optional - Assign this KDS to a station',
                ),
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('Not assigned'),
                  ),
                  ...stations.map((station) => DropdownMenuItem<int?>(
                    value: station.id,
                    child: Text(station.name),
                  )),
                ],
                onChanged: (value) => setState(() => _selectedStationId = value),
              ),
            ),
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(top: 0),
              child: ElevatedButton.icon(
                onPressed: () => _showAddStationDialog(stations),
                icon: const Icon(Icons.add, size: 20),
                label: const Text('Add Station'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
                ),
              ),
            ),
          ],
        );
      },
      loading: () => const LinearProgressIndicator(),
      error: (err, stack) => Text('Error loading stations: $err'),
    );
  }

  void _saveDevice() async {
    if (!_formKey.currentState!.validate()) return;

    try {
      final deviceRepo = ref.read(deviceRepositoryProvider);

      final port = _portController.text.isEmpty ? null : int.tryParse(_portController.text);

      if (widget.device == null) {
        // Add new device
        await deviceRepo.addDevice(
          name: _nameController.text,
          type: _type,
          ip: _ipController.text.isEmpty ? null : _ipController.text,
          port: port,
          location: _locationController.text.isEmpty ? null : _locationController.text,
          description: _descriptionController.text.isEmpty ? null : _descriptionController.text,
          isActive: _isActive,
          stationId: _type == 'KDS' ? _selectedStationId : null,
        );
      } else {
        // Update existing device
        await deviceRepo.updateDevice(
          id: widget.device!.id,
          type: widget.device!.type,
          name: _nameController.text,
          ip: _ipController.text.isEmpty ? null : _ipController.text,
          port: port,
          location: _locationController.text.isEmpty ? null : _locationController.text,
          description: _descriptionController.text.isEmpty ? null : _descriptionController.text,
          isActive: _isActive,
          stationId: widget.device!.type == 'KDS' ? _selectedStationId : null,
        );
      }

      if (mounted) {
        Navigator.pop(context);
        SnackBarHelper.showToast(widget.device == null ? 'Device added successfully' : 'Device updated successfully', kind: ToastKind.info);
      }
    } catch (e) {
      if (mounted) {
        SnackBarHelper.showToast('Error saving device: $e', kind: ToastKind.error);
      }
    }
  }

  void _showAddStationDialog(List<Station> existingStations) {
    showDialog(
      context: context,
      builder: (context) => _AddStationDialog(
        onStationAdded: (stationId) {
          setState(() => _selectedStationId = stationId);
        },
        existingStations: existingStations,
      ),
    );
  }
}

// Add Station Dialog
class _AddStationDialog extends ConsumerStatefulWidget {
  final Function(int) onStationAdded;
  final List<Station> existingStations;

  const _AddStationDialog({
    required this.onStationAdded,
    required this.existingStations,
  });

  @override
  ConsumerState<_AddStationDialog> createState() => _AddStationDialogState();
}

class _AddStationDialogState extends ConsumerState<_AddStationDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _descriptionController = TextEditingController();

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: Container(
        width: 400,
        padding: const EdgeInsets.all(24),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Add New Station',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 24),
              TextFormField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'Station Name',
                  border: OutlineInputBorder(),
                  hintText: 'e.g., Kitchen, Bar, Grill',
                ),
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Station name is required';
                  }
                  if (widget.existingStations.any((s) => s.name.toLowerCase() == value.toLowerCase())) {
                    return 'A station with this name already exists';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _descriptionController,
                decoration: const InputDecoration(
                  labelText: 'Description (Optional)',
                  border: OutlineInputBorder(),
                  hintText: 'Brief description of the station',
                ),
                maxLines: 3,
              ),
              const SizedBox(height: 24),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: _saveStation,
                    child: const Text('Add'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _saveStation() async {
    if (!_formKey.currentState!.validate()) return;

    try {
      final database = ref.read(databaseProvider);

      // Get the maximum ID and increment it
      final maxId = await (database.selectOnly(database.stations)
        ..addColumns([database.stations.id.max()]))
        .map((row) => row.read(database.stations.id.max()))
        .getSingleOrNull();

      final newId = (maxId ?? 0) + 1;

      // Insert the new station
      await database.into(database.stations).insert(
        StationsCompanion.insert(
          id: drift.Value(newId),
          name: _nameController.text,
          description: drift.Value(_descriptionController.text.isEmpty ? null : _descriptionController.text),
        ),
      );

      if (mounted) {
        widget.onStationAdded(newId);
        Navigator.pop(context);
        SnackBarHelper.showToast('Station added successfully', kind: ToastKind.info);
      }
    } catch (e) {
      if (mounted) {
        SnackBarHelper.showToast('Error adding station: $e', kind: ToastKind.error);
      }
    }
  }
}

// Device Details Dialog
class _DeviceDetailsDialog
    extends StatelessWidget {
  final DeviceRowData device;

  const _DeviceDetailsDialog({required this.device});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: Container(
        width: 500,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  device.type == 'KDS' ? Icons.tv : Icons.tablet,
                  size: 32,
                  color: Theme.of(context).primaryColor,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        device.name,
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        device.type,
                        style: TextStyle(fontSize: 14, color: Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const Divider(height: 32),
            _buildDetailRow(context, 'ID', device.id.toString()),
            if (device.type == 'KDS')
              _buildDetailRow(context, 'Station', device.stationName ?? 'Not assigned'),
            _buildDetailRow(context, 'IP Address', device.ip ?? 'Not set'),
            _buildDetailRow(context, 'Port', device.port?.toString() ?? 'Not set'),
            _buildDetailRow(context, 'Location', device.location ?? 'Not set'),
            _buildDetailRow(context, 'Description', device.description ?? 'Not set'),
            const SizedBox(height: 16),
            Row(
              children: [
                Text(
                  'Status: ',
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 14),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: device.isConnected ? Colors.green.withOpacity(0.1) : Colors.grey.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: device.isConnected ? Colors.green : Theme.of(context).colorScheme.outline),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: device.isConnected ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        device.isConnected ? 'Connected' : 'Disconnected',
                        style: TextStyle(
                          color: device.isConnected ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Text(
                  'Active: ',
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 14),
                ),
                Icon(
                  device.isActive ? Icons.check_circle : Icons.cancel,
                  color: device.isActive ? Colors.green : Colors.red,
                  size: 20,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDetailRow(BuildContext context, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              '$label:',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 14),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// The kitchen screens talking to this till right now, whether or not they
/// are registered as devices: name, stations, address, live (event stream)
/// or polling, and when they were last heard from. Hidden until one shows up.
class _LiveKdsPanel extends ConsumerWidget {
  const _LiveKdsPanel();

  static String _ago(Duration d) {
    if (d.inSeconds < 60) return '${d.inSeconds}s ago';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    return '${d.inHours} h ago';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final screens = ref.watch(kdsPresenceSnapshotProvider).valueOrNull ?? const [];
    if (screens.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final now = DateTime.now();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Kitchen screens on this till',
              style: TextStyle(
                  fontWeight: FontWeight.w700, color: scheme.onSurface)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in screens)
                Builder(builder: (context) {
                  final online = s.onlineAt(now);
                  final color = !online
                      ? scheme.onSurfaceVariant
                      : s.live
                          ? Colors.green
                          : Colors.orange;
                  final mode = !online
                      ? 'Offline'
                      : s.live
                          ? 'Live'
                          : 'Polling';
                  return Tooltip(
                    message: [
                      if (s.address != null) s.address!,
                      if (s.version != null) 'v${s.version}',
                      'Last seen ${_ago(now.difference(s.lastSeen))}',
                    ].join(' · '),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: color),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                              s.live
                                  ? Icons.bolt_rounded
                                  : Icons.sync_rounded,
                              size: 16,
                              color: color),
                          const SizedBox(width: 6),
                          Text(s.name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700)),
                          if (s.stations.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Text(s.stations.join(', '),
                                style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurfaceVariant)),
                          ],
                          const SizedBox(width: 8),
                          Text(mode,
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: color)),
                        ],
                      ),
                    ),
                  );
                }),
            ],
          ),
        ],
      ),
    );
  }
}
