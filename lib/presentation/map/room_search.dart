import 'package:flutter/material.dart';

import '../../config/site_config.dart';

class RoomSearch extends StatefulWidget {
  const RoomSearch({required this.destinations, this.selected, super.key});

  final List<DestinationConfig> destinations;
  final DestinationConfig? selected;

  @override
  State<RoomSearch> createState() => _RoomSearchState();
}

class _RoomSearchState extends State<RoomSearch> {
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final all = widget.destinations;
    final matches = _query.isEmpty
        ? all
        : all
              .where((room) => room.name.toLowerCase().contains(_query))
              .toList();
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
                  _query = value.trim().toLowerCase();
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
                        return ListTile(
                          leading: const Icon(Icons.meeting_room_outlined),
                          title: Text(room.name),
                          selected: room == widget.selected,
                          trailing: room == widget.selected
                              ? const Icon(Icons.check)
                              : null,
                          onTap: () => Navigator.pop(context, room),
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
