/* NODO 1 · CENTRAL — datos de prueba del catálogo maestro */
\set ON_ERROR_STOP on
\connect cadena_central

-- Identificadores fijos de sucursal: los usan los CHECK de fragmentación de cada nodo
INSERT INTO store (store_id, code, name, address, phone_number, email) VALUES
('00000000-0000-0000-0000-00000000000a', 'A', 'Sucursal A · Los Mochis',
 ROW('Blvd. Antonio Rosales', '1200', 'Centro', 'Los Mochis', 'Sinaloa', '81200')::address, '6688120000', 'sucursal.a@cadena.mx'),
('00000000-0000-0000-0000-00000000000b', 'B', 'Sucursal B · Culiacán',
 ROW('Av. Álvaro Obregón', '850', 'Centro', 'Culiacán', 'Sinaloa', '80000')::address, '6677150000', 'sucursal.b@cadena.mx');

INSERT INTO supplier (name, phone_number, email) VALUES
('Distribuidora del Pacífico', '6688151010', 'ventas@dpacifico.mx'),
('Lácteos del Valle',          '6677142020', 'pedidos@lacteosvalle.mx'),
('Abarrotes Sinaloa',          '6688163030', 'contacto@abarrotessin.mx'),
('Limpieza Total',             '6677174040', 'ventas@limpiezatotal.mx'),
('Bebidas del Norte',          '6688185050', 'pedidos@bebidasnorte.mx');

INSERT INTO product (sku, name, supplier_id, price)
SELECT p.sku, p.name, s.supplier_id, p.price
FROM (VALUES
 ('ABR-001', 'Arroz 1 kg',               'Abarrotes Sinaloa',          32.50),
 ('ABR-002', 'Frijol azufrado 1 kg',     'Abarrotes Sinaloa',          45.00),
 ('ABR-003', 'Aceite vegetal 900 ml',    'Abarrotes Sinaloa',          48.90),
 ('ABR-004', 'Azúcar estándar 1 kg',     'Abarrotes Sinaloa',          36.00),
 ('ABR-005', 'Harina de trigo 1 kg',     'Distribuidora del Pacífico', 29.90),
 ('ABR-006', 'Atún en agua 140 g',       'Distribuidora del Pacífico', 24.50),
 ('ABR-007', 'Café soluble 200 g',       'Distribuidora del Pacífico', 119.00),
 ('ABR-008', 'Sopa de pasta 200 g',      'Distribuidora del Pacífico', 12.00),
 ('LAC-001', 'Leche entera 1 L',         'Lácteos del Valle',          28.50),
 ('LAC-002', 'Queso fresco 400 g',       'Lácteos del Valle',          72.00),
 ('LAC-003', 'Yogur natural 1 kg',       'Lácteos del Valle',          49.00),
 ('LAC-004', 'Mantequilla 90 g',         'Lácteos del Valle',          27.00),
 ('LIM-001', 'Detergente en polvo 1 kg', 'Limpieza Total',             54.00),
 ('LIM-002', 'Cloro 1 L',                'Limpieza Total',             21.50),
 ('LIM-003', 'Jabón de barra 400 g',     'Limpieza Total',             25.00),
 ('LIM-004', 'Papel higiénico 4 rollos', 'Limpieza Total',             39.90),
 ('BEB-001', 'Agua purificada 1.5 L',    'Bebidas del Norte',          15.00),
 ('BEB-002', 'Refresco de cola 2 L',     'Bebidas del Norte',          38.00),
 ('BEB-003', 'Jugo de naranja 1 L',      'Bebidas del Norte',          33.00),
 ('BEB-004', 'Bebida isotónica 600 ml',  'Bebidas del Norte',          22.00)
) AS p(sku, name, supplier, price)
JOIN supplier s ON s.name = p.supplier;

-- Clientes: un solo INSERT llena ambos fragmentos verticales
WITH c(n, first_name, last_name, rfc, phone) AS (VALUES
 (1,  'Ana',      'López Valdez',    'LOVA900312AB1', '6681000001'),
 (2,  'Bruno',    'García Ruiz',     'GARB880521CD2', '6681000002'),
 (3,  'Carla',    'Méndez Soto',     'MESC950707EF3', '6681000003'),
 (4,  'Daniel',   'Félix Armenta',   'FEAD870115GH4', '6681000004'),
 (5,  'Elena',    'Castro Inzunza',  'CAIE920930IJ5', '6681000005'),
 (6,  'Fernando', 'Leyva Quintero',  'LEQF851204KL6', '6671000006'),
 (7,  'Gabriela', 'Ochoa Rubio',     'OORG990218MN7', '6671000007'),
 (8,  'Héctor',   'Zazueta Beltrán', 'ZABH910611OP8', '6671000008'),
 (9,  'Irma',     'Valenzuela Cota', 'VACI930825QR9', '6671000009'),
 (10, 'Jorge',    'Sánchez Lugo',    'SALJ860403ST1', '6671000010'),
 (11, 'Karla',    'Rodríguez Peña',  NULL,            '6681000011'),
 (12, 'Luis',     'Montoya Gil',     NULL,            NULL),
 (13, 'Mariana',  'Torres Avilés',   'TOAM970117UV2', '6681000013'),
 (14, 'Nicolás',  'Urías Camacho',   'UICN890728WX3', '6671000014'),
 (15, 'Olga',     'Bojórquez Ríos',  'BORO940509YZ4', '6671000015')),
g AS (
  INSERT INTO customer_general (first_name, last_name, rfc)
  SELECT first_name, last_name, rfc FROM c ORDER BY n
  RETURNING customer_id, first_name, last_name)
INSERT INTO customer_contact (customer_id, phone_number, email)
SELECT g.customer_id, c.phone, CASE WHEN c.phone IS NOT NULL THEN 'cliente' || c.n || '@correo.mx' END
FROM g JOIN c USING (first_name, last_name);

-- Fragmento central de la fragmentación mixta: niveles de planeación por sucursal
INSERT INTO stock_plan (store_id, product_id, min_stock, max_stock)
SELECT s.store_id, p.product_id,
       CASE WHEN p.sku LIKE 'BEB%' THEN 20 ELSE 10 END,
       CASE WHEN p.sku LIKE 'BEB%' THEN 120 ELSE 60 END
FROM store s CROSS JOIN product p;

SELECT 'store' AS tabla, count(*) AS filas FROM store UNION ALL
SELECT 'supplier', count(*) FROM supplier UNION ALL
SELECT 'product', count(*) FROM product UNION ALL
SELECT 'customer_general', count(*) FROM customer_general UNION ALL
SELECT 'customer_contact', count(*) FROM customer_contact UNION ALL
SELECT 'stock_plan', count(*) FROM stock_plan;
