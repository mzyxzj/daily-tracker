import 'package:flutter/services.dart';

class EventReminders {
  static const channel = MethodChannel('daily_tracker/reminders');

  static Future<bool> sync() async {
    try {
      return await channel.invokeMethod<bool>('sync') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
