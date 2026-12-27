import 'package:firebase_core/firebase_core.dart';

/// App «SBOX CLOUD iOS» trong dự án Firebase sbox-hrm (chung với các app SBOX). Đây là mã nhận diện công khai, không phải bí mật.
/// Bản Android nằm ở android/app/src/main/res/values/firebase.xml.
const firebaseIos = FirebaseOptions(
  apiKey: 'AIzaSyDZI3qB3cpRiQMLppdALdWmD-oEgS5ykjs',
  appId: '1:653364898689:ios:55205507a6fef7259c1680',
  messagingSenderId: '653364898689',
  projectId: 'sbox-hrm',
  storageBucket: 'sbox-hrm.firebasestorage.app',
  iosBundleId: 'cloud.sboxpos.com',
);
