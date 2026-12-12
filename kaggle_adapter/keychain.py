"""macOS Keychain access via the Security framework (ctypes, no pyobjc).

Credentials live ONLY in the Keychain (service com.mlserver.kaggle, brief §6).
Calls are in-process — the token never appears in any process's argv, env, or
on disk. The legacy SecKeychain* C API is used because its flat signatures map
cleanly onto ctypes (the modern SecItem CFDictionary API does not).
"""
from __future__ import annotations

import ctypes
import ctypes.util
from pathlib import Path

from . import KEYCHAIN_SERVICE, KEYCHAIN_TOKEN_ACCOUNT

_sec = ctypes.CDLL(ctypes.util.find_library("Security"))

_sec.SecKeychainAddGenericPassword.argtypes = [
    ctypes.c_void_p, ctypes.c_uint32, ctypes.c_char_p,
    ctypes.c_uint32, ctypes.c_char_p, ctypes.c_uint32, ctypes.c_void_p,
    ctypes.POINTER(ctypes.c_void_p),
]
_sec.SecKeychainAddGenericPassword.restype = ctypes.c_int32
_sec.SecKeychainFindGenericPassword.argtypes = [
    ctypes.c_void_p, ctypes.c_uint32, ctypes.c_char_p,
    ctypes.c_uint32, ctypes.c_char_p,
    ctypes.POINTER(ctypes.c_uint32), ctypes.POINTER(ctypes.c_void_p),
    ctypes.POINTER(ctypes.c_void_p),
]
_sec.SecKeychainFindGenericPassword.restype = ctypes.c_int32
_sec.SecKeychainItemModifyContent.argtypes = [
    ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32, ctypes.c_void_p,
]
_sec.SecKeychainItemModifyContent.restype = ctypes.c_int32
_sec.SecKeychainItemDelete.argtypes = [ctypes.c_void_p]
_sec.SecKeychainItemDelete.restype = ctypes.c_int32
_sec.SecKeychainItemFreeContent.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
_sec.SecKeychainItemFreeContent.restype = ctypes.c_int32

ERR_ITEM_NOT_FOUND = -25300
ERR_DUPLICATE_ITEM = -25299


class KeychainError(RuntimeError):
    pass


def _find(service: str, account: str):
    pw_len = ctypes.c_uint32(0)
    pw_data = ctypes.c_void_p()
    item = ctypes.c_void_p()
    status = _sec.SecKeychainFindGenericPassword(
        None, len(service), service.encode(), len(account), account.encode(),
        ctypes.byref(pw_len), ctypes.byref(pw_data), ctypes.byref(item),
    )
    return status, pw_len, pw_data, item


def get_token(service: str = KEYCHAIN_SERVICE, account: str = KEYCHAIN_TOKEN_ACCOUNT) -> str | None:
    status, pw_len, pw_data, item = _find(service, account)
    if status == ERR_ITEM_NOT_FOUND:
        return None
    if status != 0:
        raise KeychainError(f"Keychain find failed (OSStatus {status})")
    try:
        return ctypes.string_at(pw_data, pw_len.value).decode()
    finally:
        _sec.SecKeychainItemFreeContent(None, pw_data)
        if item:
            ctypes.CDLL(ctypes.util.find_library("CoreFoundation")).CFRelease(item)


def set_token(token: str, service: str = KEYCHAIN_SERVICE, account: str = KEYCHAIN_TOKEN_ACCOUNT) -> None:
    data = token.encode()
    status, _, _, item = _find(service, account)
    if status == 0 and item:
        try:
            rc = _sec.SecKeychainItemModifyContent(item, None, len(data), data)
        finally:
            ctypes.CDLL(ctypes.util.find_library("CoreFoundation")).CFRelease(item)
        if rc != 0:
            raise KeychainError(f"Keychain update failed (OSStatus {rc})")
        return
    if status not in (ERR_ITEM_NOT_FOUND, 0):
        raise KeychainError(f"Keychain find failed (OSStatus {status})")
    item_ref = ctypes.c_void_p()
    rc = _sec.SecKeychainAddGenericPassword(
        None, len(service), service.encode(), len(account), account.encode(),
        len(data), data, ctypes.byref(item_ref),
    )
    if rc != 0:
        raise KeychainError(f"Keychain add failed (OSStatus {rc})")
    if item_ref:
        ctypes.CDLL(ctypes.util.find_library("CoreFoundation")).CFRelease(item_ref)


def delete_token(service: str = KEYCHAIN_SERVICE, account: str = KEYCHAIN_TOKEN_ACCOUNT) -> bool:
    status, _, _, item = _find(service, account)
    if status == ERR_ITEM_NOT_FOUND:
        return False
    if status != 0:
        raise KeychainError(f"Keychain find failed (OSStatus {status})")
    try:
        rc = _sec.SecKeychainItemDelete(item)
    finally:
        ctypes.CDLL(ctypes.util.find_library("CoreFoundation")).CFRelease(item)
    if rc != 0:
        raise KeychainError(f"Keychain delete failed (OSStatus {rc})")
    return True


def has_token(service: str = KEYCHAIN_SERVICE, account: str = KEYCHAIN_TOKEN_ACCOUNT) -> bool:
    status, _, pw_data, item = _find(service, account)
    if status == 0:
        _sec.SecKeychainItemFreeContent(None, pw_data)
        if item:
            ctypes.CDLL(ctypes.util.find_library("CoreFoundation")).CFRelease(item)
        return True
    return False
