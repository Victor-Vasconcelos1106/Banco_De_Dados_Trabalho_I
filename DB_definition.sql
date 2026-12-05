create table usuarios(

cpf_usuario int not null,
nome_usario varchar(255) not null,
PRIMARY KEY(cpf_usuario)

);

create table salas(

  id_sala int not null,
  nome_sala varchar(255) not null,
  PRIMARY KEY(id_sala)

);

create table recursos(

  id_recurso int not null,
  nome_recurso varchar(255) not null,
  PRIMARY KEY(id_recurso)

);

create table sala_recurso(

  id_sala int not null,
  id_recurso int not null,
  unidades int not null, 
  FOREIGN KEY(id_sala) REFERENCES salas(id_sala) on delete cascade on update cascade,
  FOREIGN KEY(id_recurso) REFERENCES recursos(id_recurso) on delete cascade on update cascade

);

create table reservas(
  
  id_reserva int not null,
  id_sala int not null,
  cpf_usuario int not null,
  periodo tstzrange not null,
  
  PRIMARY KEY(id_reserva),
  FOREIGN KEY(id_sala) REFERENCES salas(id_sala) on delete cascade on update cascade,
  FOREIGN KEY(cpf_usuario) REFERENCES usuarios(cpf_usuario) on delete cascade on update cascade

);

INSERT INTO usuarios
SELECT random()*100000000000::int,
substring( md5( random()::text || clock_timestamp::text ) from 1 for 10 ) FROM generate_series(1,100);







