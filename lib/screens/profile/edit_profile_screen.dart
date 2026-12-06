import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../services/supabase_service.dart';
import '../../services/auth_service.dart';
import '../../models/user_model.dart';

class EditProfileScreen extends StatefulWidget {
  const EditProfileScreen({super.key});

  @override
  State<EditProfileScreen> createState() => _EditProfileScreenState();
}

class _EditProfileScreenState extends State<EditProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  
  late TextEditingController _nameController;
  late TextEditingController _usernameController;
  late TextEditingController _bioController;
  late TextEditingController _locationController;
  
  // Shabdika 3.0 revision 1 — birthday is now editable from Edit Profile
  // (it is first collected at sign-up). null = untouched.
  DateTime? _dateOfBirth;
  bool _birthdayChanged = false;
  
  bool _isLoading = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController();
    _usernameController = TextEditingController();
    _bioController = TextEditingController();
    _locationController = TextEditingController();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _usernameController.dispose();
    _bioController.dispose();
    _locationController.dispose();
    super.dispose();
  }

  void _initializeFields(UserModel user) {
    if (_nameController.text.isEmpty) {
      _nameController.text = user.name;
      _usernameController.text = user.username.replaceAll('@', '');
      _bioController.text = user.bio ?? '';
      _locationController.text = user.location ?? '';
    }
    // Shabdika 3.0 revision 1 — seed the birthday picker from the profile.
    if (_dateOfBirth == null && user.dateOfBirth != null) {
      _dateOfBirth = user.dateOfBirth;
    }
  }

  String _getCooldownMessage(DateTime lastUpdate) {
    final difference = DateTime.now().difference(lastUpdate).inDays;
    final remaining = 28 - difference;
    if (remaining <= 0) return "";
    
    if (remaining >= 7) {
      final weeks = (remaining / 7).ceil();
      return "You can change your handle again in $weeks week${weeks > 1 ? 's' : ''}.";
    }
    return "You can change your handle again in $remaining day${remaining > 1 ? 's' : ''}.";
  }

  Future<void> _handleSave() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      await SupabaseService.instance.updateProfile(
        name: _nameController.text.trim(),
        username: _usernameController.text.trim(),
        bio: _bioController.text.trim(),
        location: _locationController.text.trim(),
      );
      // Shabdika 3.0 revision 1 — save the birthday through its dedicated
      // server RPC (validated, future dates rejected).
      if (_birthdayChanged && _dateOfBirth != null) {
        final birthdayOk =
            await SupabaseService.instance.updateBirthday(_dateOfBirth!);
        if (!birthdayOk) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                  content: Text(
                      "Profile saved, but the birthday could not be updated. Please try again.")),
            );
          }
          return;
        }
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Profile updated successfully!")),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      setState(() => _errorMessage = e.toString().contains("Exception:") 
          ? e.toString().split("Exception:")[1] 
          : "Failed to update profile. Please try again.");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = AuthService.instance.currentUid;
    if (uid == null) return const Scaffold(body: Center(child: Text("Please login")));

    return StreamBuilder<UserModel?>(
      stream: SupabaseService.instance.getUserStream(uid),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        
        final user = snapshot.data!;
        _initializeFields(user);

        final cooledDown = user.lastProfileUpdate == null || 
            DateTime.now().difference(user.lastProfileUpdate!).inDays >= 28;
        
        final cooldownMsg = !cooledDown ? _getCooldownMessage(user.lastProfileUpdate!) : null;

        final col = AppColors.of(context);
        return Scaffold(
          backgroundColor: col.bg,
          appBar: AppBar(
            backgroundColor: col.surface,
            elevation: 0,
            leading: IconButton(
              icon: Icon(Icons.close_rounded, color: col.ink),
              onPressed: () => Navigator.pop(context),
            ),
            title: Text(
              "Edit Profile",
              style: GoogleFonts.playfairDisplay(
                fontWeight: FontWeight.bold,
                color: col.text,
              ),
            ),
            actions: [
              if (!_isLoading)
                TextButton(
                  onPressed: _handleSave,
                  child: Text(
                    "SAVE",
                    style: GoogleFonts.dmSans(
                      fontWeight: FontWeight.bold,
                      color: AppConstants.goldColor,
                    ),
                  ),
                )
              else
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
                ),
            ],
          ),
          body: Form(
            key: _formKey,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_errorMessage != null)
                    Container(
                      padding: const EdgeInsets.all(12),
                      margin: const EdgeInsets.only(bottom: 24),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.error_outline, color: Colors.red, size: 20),
                          const SizedBox(width: 12),
                          Expanded(child: Text(_errorMessage!, style: GoogleFonts.dmSans(color: Colors.red, fontSize: 13))),
                        ],
                      ),
                    ),
                  
                  if (cooldownMsg != null)
                    Container(
                      padding: const EdgeInsets.all(12),
                      margin: const EdgeInsets.only(bottom: 24),
                      decoration: BoxDecoration(
                        color: AppConstants.goldColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppConstants.goldColor.withOpacity(0.3)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.info_outline, color: AppConstants.goldColor, size: 20),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              cooldownMsg,
                              style: GoogleFonts.dmSans(color: AppColors.of(context).text, fontSize: 13, fontWeight: FontWeight.w500),
                            ),
                          ),
                        ],
                      ),
                    ),

                  _buildFieldLabel("FULL NAME"),
                  _buildTextField(
                    controller: _nameController,
                    hint: "Your name",
                    enabled: cooledDown,
                    validator: (v) => (v == null || v.isEmpty) ? "Name is required" : null,
                  ),
                  
                  const SizedBox(height: 24),
                  _buildFieldLabel("USERNAME"),
                  _buildTextField(
                    controller: _usernameController,
                    hint: "username",
                    enabled: cooledDown,
                    prefix: "@",
                    validator: (v) {
                      if (v == null || v.isEmpty) return "Username is required";
                      if (v.length < 3) return "Too short";
                      if (!RegExp(r'^[a-z0-9_]+$').hasMatch(v)) return "Only letters, numbers and underscores allowed";
                      return null;
                    },
                  ),
                  
                  const SizedBox(height: 24),
                  _buildFieldLabel("BIO"),
                  _buildTextField(
                    controller: _bioController,
                    hint: "Tell your soul journey...",
                    maxLines: 4,
                  ),
                  
                  const SizedBox(height: 24),
                  _buildFieldLabel("LOCATION"),
                  _buildTextField(
                    controller: _locationController,
                    hint: "City, Country",
                    icon: Icons.location_on_outlined,
                  ),

                  const SizedBox(height: 24),
                  _buildFieldLabel("BIRTHDAY"),
                  // Shabdika 3.0 revision 1 — tap to pick the birthday.
                  // Powers the Happy Birthday pill and the balloon
                  // celebration on the actual day only.
                  InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: _isLoading ? null : _pickBirthday,
                    child: InputDecorator(
                      decoration: InputDecoration(
                        prefixIcon: Icon(Icons.cake_outlined,
                            size: 20,
                            color: AppColors.of(context).muted),
                        filled: true,
                        fillColor: AppColors.of(context).surface,
                        contentPadding: const EdgeInsets.all(16),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide:
                              BorderSide(color: AppColors.of(context).border),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide:
                              BorderSide(color: AppColors.of(context).border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: const BorderSide(
                              color: AppConstants.goldColor),
                        ),
                      ),
                      child: Text(
                        _dateOfBirth == null
                            ? "Add your birthday"
                            : "${_dateOfBirth!.day} ${_monthName(_dateOfBirth!.month)} ${_dateOfBirth!.year}",
                        style: GoogleFonts.dmSans(
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                          color: _dateOfBirth == null
                              ? AppColors.of(context).muted
                              : AppColors.of(context).text,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Text(
                      "We celebrate your birthday with you — a Happy Birthday badge appears beside your name on the day.",
                      style: GoogleFonts.dmSans(
                          fontSize: 11,
                          color: AppColors.of(context).muted,
                          height: 1.4),
                    ),
                  ),

                  const SizedBox(height: 32),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ── Shabdika 3.0 revision 1 — birthday picker helpers ────────────────────
  Future<void> _pickBirthday() async {
    final now = DateTime.now();
    final initial = _dateOfBirth ?? DateTime(now.year - 20, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: (initial.year >= now.year - 100 && initial.isBefore(now))
          ? initial
          : DateTime(now.year - 20, now.month, now.day),
      firstDate: DateTime(now.year - 100),
      lastDate: now,
      helpText: 'Select your birthday',
    );
    if (picked != null && mounted) {
      setState(() {
        _dateOfBirth = picked;
        _birthdayChanged = true;
      });
    }
  }

  String _monthName(int m) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return months[(m - 1).clamp(0, 11)];
  }

  Widget _buildFieldLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Text(
        label,
        style: GoogleFonts.dmSans(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          color: AppColors.of(context).muted,
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String hint,
    bool enabled = true,
    int maxLines = 1,
    String? prefix,
    IconData? icon,
    String? Function(String?)? validator,
  }) {
    return TextFormField(
      controller: controller,
      enabled: enabled && !_isLoading,
      maxLines: maxLines,
      style: GoogleFonts.dmSans(fontSize: 16, fontWeight: FontWeight.w500),
      validator: validator,
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: GoogleFonts.dmSans(color: AppColors.of(context).muted),
        prefixText: prefix,
        prefixIcon: icon != null ? Icon(icon, size: 20, color: AppColors.of(context).muted) : null,
        filled: true,
        fillColor: enabled ? AppColors.of(context).surface : AppColors.of(context).card,
        contentPadding: const EdgeInsets.all(16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: AppColors.of(context).border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: AppColors.of(context).border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: AppConstants.goldColor),
        ),
      ),
    );
  }
}
