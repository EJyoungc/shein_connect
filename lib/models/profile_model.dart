enum UserRole {
  customer,
  admin;

  static UserRole fromString(String? value) {
    if (value == 'admin') return UserRole.admin;
    return UserRole.customer;
  }
}

class ProfileModel {
  final String id;
  final String fullName;
  final String phoneNumber;
  final String? email;
  final String? gender;
  final UserRole role;
  final bool isActive;
  final DateTime? createdAt;

  const ProfileModel({
    required this.id,
    required this.fullName,
    required this.phoneNumber,
    this.email,
    this.gender,
    this.role = UserRole.customer,
    this.isActive = true,
    this.createdAt,
  });

  bool get isAdmin => role == UserRole.admin;

  factory ProfileModel.fromJson(Map<String, dynamic> json) {
    return ProfileModel(
      id: json['id'] as String,
      fullName: json['full_name'] as String? ?? '',
      phoneNumber: json['phone_number'] as String? ?? '',
      email: json['email'] as String?,
      gender: json['gender'] as String?,
      role: UserRole.fromString(json['role'] as String?),
      isActive: json['is_active'] as bool? ?? true,
      createdAt: json['created_at'] != null ? DateTime.tryParse(json['created_at'] as String) : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'full_name': fullName,
      'phone_number': phoneNumber,
      if (email != null) 'email': email,
      if (gender != null) 'gender': gender,
      'role': role.name,
      'is_active': isActive,
      if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
    };
  }

  ProfileModel copyWith({
    String? fullName,
    String? phoneNumber,
    String? email,
    String? gender,
    UserRole? role,
    bool? isActive,
  }) {
    return ProfileModel(
      id: id,
      fullName: fullName ?? this.fullName,
      phoneNumber: phoneNumber ?? this.phoneNumber,
      email: email ?? this.email,
      gender: gender ?? this.gender,
      role: role ?? this.role,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt,
    );
  }
}
