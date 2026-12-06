// ignore_for_file: deprecated_member_use, use_build_context_synchronously, unused_local_variable

import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../utils/constants.dart';
import '../../utils/app_theme.dart';
import '../../services/supabase_service.dart';
import '../../services/auth_service.dart';
import 'categories_screen.dart';

class ProfileInfoScreen extends StatefulWidget {
  final String? initialName;
  const ProfileInfoScreen({super.key, this.initialName});

  @override
  State<ProfileInfoScreen> createState() => _ProfileInfoScreenState();
}

class _ProfileInfoScreenState extends State<ProfileInfoScreen> {
  final SupabaseService _supabaseService = SupabaseService.instance;
  final ImagePicker _picker = ImagePicker();
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _bioController = TextEditingController();
  final TextEditingController _locationController = TextEditingController();

  // Shabdika 3.0 — date of birth collected at sign-up; powers the automatic
  // birthday celebration (balloons + pills). Stored as a plain date, never
  // displayed to other users.
  DateTime? _dateOfBirth;

  File? _profileImage;
  bool _isLoading = false;
  String? _serverUsernameError;
  String? _dobError; // Shabdika 3.0 — DOB validation message

  /// Shabdika 3.0 — date-of-birth picker with sane bounds (min 5 y/o,
  /// max 100 y/o). Required at sign-up so the birthday system works.
  Future<void> _pickDateOfBirth() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dateOfBirth ?? DateTime(now.year - 20, now.month, now.day),
      firstDate: DateTime(now.year - 100),
      lastDate: DateTime(now.year - 5),
      helpText: 'Select your date of birth',
      errorInvalidText: 'Enter a valid date of birth',
    );
    if (picked != null) {
      setState(() {
        _dateOfBirth = picked;
        _dobError = null;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialName != null && widget.initialName!.isNotEmpty) {
      _nameController.text = widget.initialName!;
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _usernameController.dispose();
    _bioController.dispose();
    _locationController.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    try {
      final XFile? pickedFile = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        imageQuality: 75,
      );
      
      if (pickedFile != null) {
        setState(() {
          _profileImage = File(pickedFile.path);
        });
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text("Gallery error: $e")),
      );
    }
  }

  Future<void> _handleSave() async {
    final form = _formKey.currentState;
    if (form == null || !form.validate()) {
      return; 
    }

    // Shabdika 3.0 — DOB is required at sign-up (powers the birthday system).
    if (_dateOfBirth == null) {
      setState(() => _dobError = "Please select your date of birth");
      return;
    }

    setState(() {
      _isLoading = true;
      _serverUsernameError = null;
    });
    
    try {
      final usernameClean = _usernameController.text.trim().replaceAll('@', '');
      
      // Step 1: Username Check
      final isAvailable = await _supabaseService.isUsernameAvailable(usernameClean);
      if (!isAvailable) {
        setState(() {
          _serverUsernameError = "This handle is already claimed.";
          _isLoading = false;
        });
        _formKey.currentState?.validate(); 
        return;
      }

      // Step 2: Upload Image to Supabase Storage
      String? cloudImageUrl;
      final uid = AuthService.instance.currentUid;
      if (uid == null) throw Exception("User session lost. Please re-login.");

      if (_profileImage != null) {
        cloudImageUrl = await _supabaseService.uploadMedia(
          file: _profileImage!,
          path: 'avatars/$uid',
          bucket: 'profile_images',
        );
      }

      // Step 3: Save to Supabase
      // Task 68 — store the handle WITHOUT the '@' prefix. It used to save
      // "@handle", so every "@handle" render site displayed "@@handle".
      await _supabaseService.saveProfileInfo(
        name: _nameController.text.trim(),
        username: usernameClean,
        bio: _bioController.text.trim(),
        location: _locationController.text.trim(),
        profileImageUrl: cloudImageUrl,
        dateOfBirth: _dateOfBirth, // Shabdika 3.0 — birthday system
      );
      
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(builder: (context) => const CategoriesScreen()),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("Persistence Error: ${e.toString()}"),
          backgroundColor: AppConstants.roseColor,
        ),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.of(context).bg,
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            children: [
              // Top Navigation Bar
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
                decoration: const BoxDecoration(
                  color: AppConstants.inkColor,
                  borderRadius: BorderRadius.only(
                    bottomLeft: Radius.circular(32),
                    bottomRight: Radius.circular(32),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Step 1 of 3 · Digital Identity",
                      style: GoogleFonts.dmSans(
                        fontSize: 11,
                        color: AppConstants.gold2Color,
                        letterSpacing: 1.2,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      "Perfect your profile",
                      style: GoogleFonts.playfairDisplay(
                        fontSize: 24,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 16),
                    // Progress Indicator
                    Stack(
                      children: [
                        Container(
                          height: 3,
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                        FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: 0.33,
                          child: Container(
                            height: 3,
                            decoration: BoxDecoration(
                              color: AppConstants.goldColor,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 32),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Avatar Section
                    Center(
                      child: GestureDetector(
                        onTap: _pickImage,
                        child: Column(
                          children: [
                            Container(
                              width: 100,
                              height: 100,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                border: Border.all(color: AppConstants.borderColor, width: 2),
                                shape: BoxShape.circle,
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.05),
                                    blurRadius: 10,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                                image: _profileImage != null 
                                  ? DecorationImage(image: FileImage(_profileImage!), fit: BoxFit.cover)
                                  : null,
                              ),
                              child: _profileImage == null 
                                ? Center(
                                    child: Icon(Icons.add_a_photo_outlined, 
                                      color: AppConstants.goldColor.withOpacity(0.6), 
                                      size: 32
                                    ),
                                  )
                                : null,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _profileImage == null ? "Add professional photo" : "Update photo",
                              style: GoogleFonts.dmSans(
                                fontSize: 13, 
                                color: AppConstants.inkColor,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    
                    const SizedBox(height: 40),
                    
                    // Fields
                    _buildFormField(
                      label: "Full Name",
                      controller: _nameController,
                      hint: "e.g. Ramdhari Singh Dinkar",
                      validator: (v) => (v == null || v.isEmpty) ? "Legal name is required" : null,
                    ),
                    const SizedBox(height: 20),
                    _buildFormField(
                      label: "Writer Handle",
                      controller: _usernameController,
                      hint: "@username",
                      prefix: "@",
                      validator: (v) {
                        if (v == null || v.isEmpty) return "Handle is required";
                        if (v.length < 3) return "Handle must be min. 3 characters";
                        if (_serverUsernameError != null) return _serverUsernameError;
                        return null;
                      },
                    ),
                    const SizedBox(height: 20),
                    _buildFormField(
                      label: "Bio / Description",
                      controller: _bioController,
                      hint: "Share your writer's philosophy...",
                      isMultiline: true,
                      maxLines: 4,
                      validator: (v) => (v == null || v.isEmpty) ? "Please share a short bio" : null,
                    ),
                    const SizedBox(height: 20),
                    _buildFormField(
                      label: "Location",
                      controller: _locationController,
                      hint: "e.g. Lucknow, India",
                      validator: (v) => (v == null || v.isEmpty) ? "Location helps in localized discovery" : null,
                    ),

                    const SizedBox(height: 20),

                    // Shabdika 3.0 — Date of Birth (sign-up field)
                    GestureDetector(
                      onTap: _pickDateOfBirth,
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: AppColors.of(context).surface,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                              color: AppColors.of(context).border),
                        ),
                        child: Row(children: [
                          Icon(Icons.cake_rounded,
                              color: AppConstants.goldColor, size: 20),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text("DATE OF BIRTH",
                                      style: GoogleFonts.dmSans(
                                          fontSize: 10,
                                          color:
                                              AppColors.of(context).muted,
                                          fontWeight: FontWeight.bold,
                                          letterSpacing: 1.2)),
                                  const SizedBox(height: 4),
                                  Text(
                                    _dateOfBirth == null
                                        ? "Select your date of birth"
                                        : "${_dateOfBirth!.day}/${_dateOfBirth!.month}/${_dateOfBirth!.year}",
                                    style: GoogleFonts.dmSans(
                                        fontSize: 15,
                                        color: _dateOfBirth == null
                                            ? AppColors.of(context).muted
                                            : AppColors.of(context).text),
                                  ),
                                ]),
                          ),
                          const Icon(Icons.calendar_today_rounded,
                              size: 16, color: Colors.grey),
                        ]),
                      ),
                    ),
                    if (_dobError != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6, left: 4),
                        child: Text(_dobError!,
                            style: GoogleFonts.dmSans(
                                fontSize: 12,
                                color: AppConstants.roseColor)),
                      ),

                    const SizedBox(height: 40),
                    
                    ElevatedButton(
                      onPressed: _isLoading ? null : _handleSave,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppConstants.inkColor,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                        elevation: 0,
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                            )
                          : Text(
                              "Finalize Profile →",
                              style: GoogleFonts.dmSans(fontSize: 15, fontWeight: FontWeight.w600),
                            ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFormField({
    required String label,
    required TextEditingController controller,
    required String hint,
    String? prefix,
    bool isMultiline = false,
    int maxLines = 1,
    String? Function(String?)? validator,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: GoogleFonts.dmSans(
            fontSize: 10,
            color: AppColors.of(context).muted,
            fontWeight: FontWeight.bold,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 8),
        TextFormField(
          controller: controller,
          maxLines: maxLines,
          validator: validator,
          style: GoogleFonts.dmSans(fontSize: 15, color: AppColors.of(context).text),
          onChanged: (val) {
            // Only rebuild when there is actually an error to clear —
            // unconditional setState here meant a full-screen rebuild on
            // every keystroke while typing the handle.
            if (label == "Writer Handle" && _serverUsernameError != null) {
              setState(() => _serverUsernameError = null);
            }
          },
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: AppColors.of(context).muted),
            prefixText: prefix,
            prefixStyle: GoogleFonts.dmSans(color: AppConstants.goldColor, fontWeight: FontWeight.bold),
            fillColor: AppColors.of(context).surface,
            filled: true,
            contentPadding: const EdgeInsets.all(16),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: AppColors.of(context).border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: AppConstants.goldColor, width: 1.5),
            ),
            errorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: AppConstants.roseColor),
            ),
            focusedErrorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: const BorderSide(color: AppConstants.roseColor, width: 1.5),
            ),
            errorStyle: GoogleFonts.dmSans(fontSize: 12, color: AppConstants.roseColor),
          ),
        ),
      ],
    );
  }
}