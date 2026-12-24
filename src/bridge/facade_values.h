// Lyra — Obj-C values to and from QVariant, for the facade categories that
// address engine values by name (Settings, Panels).  Obj-C++ only; never
// imported from Swift.

#pragma once

#import <Foundation/Foundation.h>

#include <QString>
#include <QVariant>
#include <QVariantList>
#include <QVariantMap>

#include <cstring>

namespace lyra::bridge::facade_values {

// A property or return value as an Obj-C value (NSNumber, NSString, NSArray,
// NSDictionary), or nil for a kind the native windows do not show.
inline id boxed(const QVariant &v)
{
    switch (v.typeId()) {
    case QMetaType::QVariantList:
    case QMetaType::QStringList: {
        NSMutableArray *out = [NSMutableArray array];
        for (const QVariant &e : v.toList())
            if (id b = boxed(e)) [out addObject:b];
        return out;
    }
    case QMetaType::QVariantMap: {
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        const QVariantMap m = v.toMap();
        for (auto it = m.cbegin(); it != m.cend(); ++it)
            if (id b = boxed(it.value())) out[it.key().toNSString()] = b;
        return out;
    }
    case QMetaType::Bool: return @(v.toBool());
    case QMetaType::Int:
    case QMetaType::UInt:
    case QMetaType::LongLong: return @(v.toLongLong());
    case QMetaType::Double:
    case QMetaType::Float: return @(v.toDouble());
    case QMetaType::QString: return v.toString().toNSString();
    default: return nil;   // QVariant / QByteArray etc. stay out of the native panes
    }
}

// `value` converted for a property of `type`; invalid when the kinds differ.
inline QVariant unboxed(id value, int type)
{
    if ([value isKindOfClass:[NSString class]])
        return type == QMetaType::QString ? QVariant(QString::fromNSString((NSString *)value)) : QVariant();
    if (![value isKindOfClass:[NSNumber class]]) return {};
    NSNumber *n = value;
    switch (type) {
    case QMetaType::Bool: return QVariant(n.boolValue);
    case QMetaType::Int: return QVariant(static_cast<int>(n.integerValue));
    case QMetaType::UInt: return QVariant(static_cast<uint>(n.unsignedIntegerValue));
    case QMetaType::LongLong: return QVariant(static_cast<qlonglong>(n.longLongValue));
    case QMetaType::Double: return QVariant(n.doubleValue);
    case QMetaType::Float: return QVariant(n.floatValue);
    default: return {};
    }
}

// Any Obj-C value as a QVariant, kind preserved (BOOL stays bool).
inline QVariant anyVariant(id value)
{
    if (!value || value == [NSNull null]) return {};
    if ([value isKindOfClass:[NSString class]]) return QString::fromNSString((NSString *)value);
    if ([value isKindOfClass:[NSNumber class]]) {
        NSNumber *n = value;
        const char *t = n.objCType;
        if (n == (id)kCFBooleanTrue || n == (id)kCFBooleanFalse || !strcmp(t, "c") || !strcmp(t, "B"))
            return QVariant(n.boolValue ? true : false);
        if (!strcmp(t, "d") || !strcmp(t, "f")) return QVariant(n.doubleValue);
        return QVariant(static_cast<qlonglong>(n.longLongValue));
    }
    if ([value isKindOfClass:[NSArray class]]) {
        QVariantList out;
        for (id e in (NSArray *)value) out.append(anyVariant(e));
        return out;
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        QVariantMap out;
        NSDictionary *d = value;
        for (NSString *k in d) out.insert(QString::fromNSString(k), anyVariant(d[k]));
        return out;
    }
    return {};
}

} // namespace lyra::bridge::facade_values
