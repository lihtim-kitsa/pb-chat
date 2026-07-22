import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:app/screens/auth_screen.dart';
import 'package:app/settings_screen.dart'; // Existing encryption settings

class SettingsUiScreen extends StatefulWidget {
  final String username;
  final String name;

  const SettingsUiScreen({Key? key, required this.username, required this.name}) : super(key: key);

  @override
  State<SettingsUiScreen> createState() => _SettingsUiScreenState();
}

class _SettingsUiScreenState extends State<SettingsUiScreen> {

  Future<void> _logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear(); // Clear all data
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (context) => const AuthScreen()),
      (Route<dynamic> route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Colors based on the dark theme from the screenshot
    const backgroundColor = Color(0xFF111111);
    const surfaceColor = Color(0xFF222222);
    const textColor = Colors.white;
    const subtitleColor = Colors.grey;

    return Scaffold(
      backgroundColor: backgroundColor,
      appBar: AppBar(
        backgroundColor: backgroundColor,
        elevation: 0,
        title: Text(widget.name, style: const TextStyle(color: textColor, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: textColor),
      ),
      body: SingleChildScrollView(
        child: Column(
          children: [
            // Search Bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
              child: Container(
                decoration: BoxDecoration(
                  color: surfaceColor,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: const TextField(
                  style: TextStyle(color: textColor),
                  decoration: InputDecoration(
                    hintText: 'Search',
                    hintStyle: TextStyle(color: subtitleColor),
                    prefixIcon: Icon(Icons.search, color: subtitleColor),
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ),
            
            const SizedBox(height: 24),
            
            // Current Mood and Profile Picture
            Center(
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    decoration: BoxDecoration(
                      color: surfaceColor,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: const Text('Current mood', style: TextStyle(color: textColor)),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    width: 120,
                    height: 120,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: surfaceColor, width: 2),
                      image: const DecorationImage(
                        image: AssetImage('assets/daft_punk.jpg'), // Placeholder or fallback
                        fit: BoxFit.cover,
                      ),
                    ),
                    child: const Icon(Icons.person, size: 60, color: Colors.grey), // Fallback if image fails
                  ),
                ],
              ),
            ),
            
            const SizedBox(height: 32),
            
            // Menu Items
            _buildMenuItem(
              icon: Icons.person_outline,
              title: 'Profile',
              subtitle: 'Name, profile picture, username',
              onTap: () {},
            ),
            _buildMenuItem(
              icon: Icons.vpn_key_outlined,
              title: 'Account',
              subtitle: 'Security notifications, account info',
              onTap: () {},
            ),
            _buildMenuItem(
              icon: Icons.lock_outline,
              title: 'Privacy',
              subtitle: 'Blocked contacts, disappearing messages',
              onTap: () {},
            ),
            _buildMenuItem(
              icon: Icons.chat_bubble_outline,
              title: 'Chats',
              subtitle: 'Theme, wallpaper, encryption settings',
              onTap: () {
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => SettingsScreen(dbPath: 'app_${widget.username}.db')));
              },
            ),
            _buildMenuItem(
              icon: Icons.notifications_none,
              title: 'Notifications',
              subtitle: 'Messages, groups, sounds',
              onTap: () {},
            ),
            _buildMenuItem(
              icon: Icons.keyboard_outlined,
              title: 'Keyboard shortcuts',
              subtitle: 'Quick actions',
              onTap: () {},
            ),
            
            const SizedBox(height: 16),
            const Divider(color: Colors.white12),
            
            // Logout
            ListTile(
              leading: const Icon(Icons.logout, color: Colors.redAccent, size: 28),
              title: const Text('Log out', style: TextStyle(color: Colors.redAccent, fontSize: 16, fontWeight: FontWeight.w500)),
              onTap: () {
                showDialog(
                  context: context,
                  builder: (context) => AlertDialog(
                    backgroundColor: surfaceColor,
                    title: const Text('Log out', style: TextStyle(color: textColor)),
                    content: const Text('Are you sure you want to log out?', style: TextStyle(color: subtitleColor)),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel', style: TextStyle(color: textColor))),
                      TextButton(onPressed: () {
                        Navigator.pop(context);
                        _logout();
                      }, child: const Text('Log out', style: TextStyle(color: Colors.redAccent))),
                    ],
                  ),
                );
              },
            ),
            
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuItem({required IconData icon, required String title, required String subtitle, required VoidCallback onTap}) {
    return ListTile(
      leading: Padding(
        padding: const EdgeInsets.only(top: 4.0),
        child: Icon(icon, color: Colors.grey[400], size: 28),
      ),
      title: Text(title, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w500)),
      subtitle: Text(subtitle, style: const TextStyle(color: Colors.grey, fontSize: 14)),
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
    );
  }
}
