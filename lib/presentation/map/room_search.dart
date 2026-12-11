import 'package:flutter/material.dart';

import '../../engine/navigation/destination_service.dart';

class RoomSearch extends StatefulWidget {
  const RoomSearch({required this.destinations, this.selectedId, super.key});

  final DestinationService destinations;
  final String? selectedId;

  @override
  State<RoomSearch> createState() => _RoomSearchState();
}

class _RoomSearchState extends State<RoomSearch> {
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final all = widget.destinations.all;
    final matches = widget.destinations.search(_query).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Rooms')),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: TextField(
                autofocus: all.isNotEmpty,
                enabled: all.isNotEmpty,
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  labelText: 'Search rooms',
                  prefixIcon: Icon(Icons.search),
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) => setState(() {
                  _query = value;
                }),
              ),
            ),
            Expanded(
              child: matches.isEmpty
                  ? Center(
                      child: Text(
                        all.isEmpty
                            ? 'No rooms configured'
                            : 'No matching rooms',
                      ),
                    )
                  : ListView.builder(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: matches.length,
                      itemBuilder: (context, index) {
                        final room = matches[index];
                        final selected = room.config.id == widget.selectedId;
                        return ListTile(
                          leading: const Icon(Icons.meeting_room_outlined),
                          title: Text(room.config.name),
                          subtitle: switch (room.availability) {
                            DestinationAvailability.available => null,
                            DestinationAvailability.alignmentPending
                                when room.config.provisionalDoorId != null &&
                                    room.config.entrances.isEmpty =>
                              const Text(
                                'Provisional entrance · guidance unavailable',
                              ),
                            DestinationAvailability.alignmentPending =>
                              const Text('Map alignment pending'),
                            DestinationAvailability.entranceUnverified =>
                              const Text('Entrance unverified'),
                            DestinationAvailability.inaccessible => const Text(
                              'Corridor access unavailable',
                            ),
                            DestinationAvailability.disabled => const Text(
                              'Destination unavailable',
                            ),
                          },
                          selected: selected,
                          trailing: selected ? const Icon(Icons.check) : null,
                          onTap: () => Navigator.pop(context, room.config.id),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
