import '../models/device.dart';

RemoteDevice? findDuplicateRoom(
  List<RemoteDevice> existing,
  RemoteDevice candidate,
) {
  for (final device in existing) {
    if (device.baseUrl == candidate.baseUrl) return device;
  }
  return null;
}

RemoteDevice? findDuplicateRoomExcept(
  List<RemoteDevice> existing,
  RemoteDevice candidate,
  String selfId,
) => findDuplicateRoom([
  for (final device in existing)
    if (device.id != selfId) device,
], candidate);
